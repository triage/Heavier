#!/usr/bin/env ruby
# frozen_string_literal: true

# Updates the default App Clip experience localizations (subtitles) in
# App Store Connect for a given app version.
#
# Reads subtitles from fastlane/app_clip_metadata/{locale}/subtitle.txt and
# writes them via the App Store Connect API (no fastlane/spaceship needed).
#
# Usage:
#   ruby fastlane/scripts/update_app_clip_experience.rb \
#     --bundle-id com.example.app \
#     --version 1.34.0 \
#     --key-id ABC123XYZ \
#     --issuer-id 12345678-1234-1234-1234-123456789012 \
#     --key-filepath ~/.appstoreconnect/AuthKey_ABC123XYZ.p8 \
#     [--metadata-dir fastlane/app_clip_metadata] \
#     [--dry-run]

require 'json'
require 'net/http'
require 'openssl'
require 'optparse'
require 'uri'
require 'base64'

API_HOST = 'api.appstoreconnect.apple.com'
API_BASE = "https://#{API_HOST}/v1"

def parse_options
  opts = {
    metadata_dir: File.expand_path('../app_clip_metadata', __dir__),
    dry_run: false
  }

  OptionParser.new do |o|
    o.on('--bundle-id BUNDLE_ID') { |v| opts[:bundle_id] = v }
    o.on('--version VERSION') { |v| opts[:version] = v }
    o.on('--key-id KEY_ID') { |v| opts[:key_id] = v }
    o.on('--issuer-id ISSUER_ID') { |v| opts[:issuer_id] = v }
    o.on('--key-filepath PATH') { |v| opts[:key_filepath] = File.expand_path(v) }
    o.on('--metadata-dir DIR') { |v| opts[:metadata_dir] = File.expand_path(v) }
    o.on('--dry-run') { opts[:dry_run] = true }
  end.parse!

  %i[bundle_id key_id issuer_id key_filepath].each do |key|
    raise "Missing required option: --#{key.to_s.tr('_', '-')}" unless opts[key]
  end

  opts
end

# Minimal ES256 JWT for App Store Connect.
def build_token(key_id:, issuer_id:, key_filepath:)
  header = { alg: 'ES256', kid: key_id, typ: 'JWT' }
  payload = {
    iss: issuer_id,
    iat: Time.now.to_i,
    exp: Time.now.to_i + 20 * 60,
    aud: 'appstoreconnect-v1'
  }

  enc = ->(h) { Base64.urlsafe_encode64(JSON.dump(h), padding: false) }
  signing_input = "#{enc.call(header)}.#{enc.call(payload)}"

  key = OpenSSL::PKey::EC.new(File.read(key_filepath))
  der = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest(signing_input))
  # Convert ASN.1 signature to fixed-length 64-byte (r||s)
  asn = OpenSSL::ASN1.decode(der)
  r = asn.value[0].value.to_s(2).rjust(32, "\x00".b)
  s = asn.value[1].value.to_s(2).rjust(32, "\x00".b)
  signature = Base64.urlsafe_encode64(r + s, padding: false)

  "#{signing_input}.#{signature}"
end

class ASC
  def initialize(token)
    @token = token
    @http = Net::HTTP.new(API_HOST, 443)
    @http.use_ssl = true
  end

  def request(method, path_or_url, body: nil, query: nil)
    uri = path_or_url.start_with?('http') ? URI(path_or_url) : URI("#{API_BASE}#{path_or_url}")
    uri.query = URI.encode_www_form(query) if query && !query.empty?

    req_class = {
      get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch
    }.fetch(method)
    req = req_class.new(uri.request_uri)
    req['Authorization'] = "Bearer #{@token}"
    req['Content-Type'] = 'application/json'
    req.body = JSON.dump(body) if body

    res = @http.request(req)
    unless res.code.to_i.between?(200, 299)
      raise "ASC #{method.upcase} #{uri} failed: #{res.code} #{res.body}"
    end

    res.body.to_s.empty? ? nil : JSON.parse(res.body)
  end
end

def find_app(asc, bundle_id)
  data = asc.request(:get, '/apps', query: { 'filter[bundleId]' => bundle_id, 'limit' => 1 })
  app = data['data'].first
  raise "No app found for bundle id #{bundle_id}" unless app

  app
end

def find_app_clip(asc, app_id)
  data = asc.request(:get, "/apps/#{app_id}/appClips", query: { 'limit' => 1 })
  clip = data['data'].first
  raise 'App has no App Clip configured' unless clip

  clip
end

# Find the default experience matching the requested version. Falls back to
# the most recently created experience if no version match is found.
def find_default_experience(asc, app_clip_id, version)
  data = asc.request(
    :get,
    "/appClips/#{app_clip_id}/appClipDefaultExperiences",
    query: {
      'include' => 'releaseWithAppStoreVersion',
      'limit' => 50
    }
  )

  experiences = data['data']
  included = data['included'] || []
  versions_by_id = included
                   .select { |i| i['type'] == 'appStoreVersions' }
                   .each_with_object({}) { |i, h| h[i['id']] = i['attributes']['versionString'] }

  match = experiences.find do |exp|
    rel = exp.dig('relationships', 'releaseWithAppStoreVersion', 'data')
    rel && versions_by_id[rel['id']] == version
  end

  return match if match

  warn "No default experience found tied to version #{version}; using first available."
  experiences.first || raise('App Clip has no default experience configured')
end

def fetch_localizations(asc, experience_id)
  results = []
  url = "#{API_BASE}/appClipDefaultExperiences/#{experience_id}/appClipDefaultExperienceLocalizations?limit=50"
  loop do
    data = asc.request(:get, url)
    results.concat(data['data'])
    next_link = data.dig('links', 'next')
    break unless next_link

    url = next_link
  end
  results
end

def load_subtitles(metadata_dir)
  Dir.glob(File.join(metadata_dir, '*', 'subtitle.txt')).each_with_object({}) do |path, h|
    locale = File.basename(File.dirname(path))
    subtitle = File.read(path).strip
    h[locale] = subtitle unless subtitle.empty?
  end
end

def update_localization(asc, loc_id, subtitle, dry_run:)
  if dry_run
    puts "  [dry-run] PATCH localization #{loc_id} subtitle=#{subtitle.inspect}"
    return
  end

  asc.request(
    :patch,
    "/appClipDefaultExperienceLocalizations/#{loc_id}",
    body: {
      data: {
        type: 'appClipDefaultExperienceLocalizations',
        id: loc_id,
        attributes: { subtitle: subtitle }
      }
    }
  )
end

def create_localization(asc, experience_id, locale, subtitle, dry_run:)
  if dry_run
    puts "  [dry-run] POST new localization locale=#{locale} subtitle=#{subtitle.inspect}"
    return
  end

  asc.request(
    :post,
    '/appClipDefaultExperienceLocalizations',
    body: {
      data: {
        type: 'appClipDefaultExperienceLocalizations',
        attributes: { locale: locale, subtitle: subtitle },
        relationships: {
          appClipDefaultExperience: {
            data: { type: 'appClipDefaultExperiences', id: experience_id }
          }
        }
      }
    }
  )
end

def main
  opts = parse_options
  token = build_token(
    key_id: opts[:key_id],
    issuer_id: opts[:issuer_id],
    key_filepath: opts[:key_filepath]
  )
  asc = ASC.new(token)

  subtitles = load_subtitles(opts[:metadata_dir])
  raise "No subtitle.txt files found under #{opts[:metadata_dir]}" if subtitles.empty?

  puts "Found subtitles for #{subtitles.size} locales: #{subtitles.keys.join(', ')}"

  app = find_app(asc, opts[:bundle_id])
  puts "App: #{app.dig('attributes', 'name')} (#{app['id']})"

  app_clip = find_app_clip(asc, app['id'])
  puts "App Clip: #{app_clip['id']}"

  experience = find_default_experience(asc, app_clip['id'], opts[:version])
  puts "Default Experience: #{experience['id']}"

  existing = fetch_localizations(asc, experience['id'])
  existing_by_locale = existing.each_with_object({}) do |loc, h|
    h[loc['attributes']['locale']] = loc
  end

  subtitles.each do |locale, subtitle|
    if subtitle.length > 43
      warn "  #{locale}: subtitle exceeds 43 chars (#{subtitle.length}); App Store Connect will reject it."
    end

    if (loc = existing_by_locale[locale])
      current = loc.dig('attributes', 'subtitle')
      if current == subtitle
        puts "  #{locale}: unchanged"
      else
        puts "  #{locale}: updating (#{current.inspect} -> #{subtitle.inspect})"
        update_localization(asc, loc['id'], subtitle, dry_run: opts[:dry_run])
      end
    else
      puts "  #{locale}: creating (#{subtitle.inspect})"
      create_localization(asc, experience['id'], locale, subtitle, dry_run: opts[:dry_run])
    end
  end

  puts opts[:dry_run] ? 'Dry run complete.' : 'Done.'
end

main if $PROGRAM_NAME == __FILE__

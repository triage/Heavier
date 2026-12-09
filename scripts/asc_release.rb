#!/usr/bin/env ruby
# frozen_string_literal: true

# App Store Connect release steps that fastlane doesn't cover, run from GitHub
# Actions (see .github/workflows/submit-app-store-release.yml).
#
#   ruby scripts/asc_release.rb copy-app-clip VERSION
#       Gives VERSION an App Clip default experience copied from the latest
#       earlier version that has one (the "use content from a previous version"
#       choice in App Store Connect): action, subtitles, header image and the
#       App Clip invocation URLs for App Review. Does nothing if VERSION
#       already has one.
#
#   ruby scripts/asc_release.rb submit VERSION [--build N] [--release manual|after_approval] [--no-submit]
#       Attaches a processed build to VERSION (build N, or the latest valid
#       build of VERSION), sets how it is released once approved, and submits
#       it for App Review. With --no-submit it stops before submitting.
#
# Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILEPATH (the .p8 file).
# Lines written to $GITHUB_STEP_SUMMARY, when set, show up on the run's page.

require 'json'
require 'jwt'
require 'net/http'
require 'openssl'
require 'optparse'
require 'rubygems'
require 'uri'

module ASCRelease
  BUNDLE_ID = 'com.strategicinformationservices.Overload'
  PLATFORM = 'IOS'

  # Raised for anything that should stop the run with a readable message.
  class Error < StandardError; end

  # Minimal JSON:API client for the App Store Connect API.
  class Client
    BASE_URL = 'https://api.appstoreconnect.apple.com'
    # Apple rejects tokens that live longer than 20 minutes.
    TOKEN_LIFETIME_SECONDS = 20 * 60
    # Renew the token this long before it expires.
    TOKEN_RENEW_MARGIN_SECONDS = 60
    # Largest page size most list endpoints accept.
    PAGE_LIMIT = 200

    def initialize(key_id:, issuer_id:, key_path:)
      @key_id = key_id
      @issuer_id = issuer_id
      @key = OpenSSL::PKey::EC.new(File.read(key_path))
      @token = nil
      @token_expiry = 0
    end

    def get(path, params = {})
      request(:get, path, params: params)
    end

    # GETs every page of a list endpoint and returns all `data` entries.
    def get_all(path, params = {})
      results = []
      url = build_url(path, { limit: PAGE_LIMIT }.merge(params))
      while url
        body = request(:get, url)
        results.concat(body['data'] || [])
        url = body.dig('links', 'next')
      end
      results
    end

    def post(path, body)
      request(:post, path, body: body)
    end

    def patch(path, body)
      request(:patch, path, body: body)
    end

    private

    def request(method, path_or_url, params: {}, body: nil)
      uri = URI(path_or_url.start_with?('http') ? path_or_url : build_url(path_or_url, params))
      klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(method)
      req = klass.new(uri)
      req['Authorization'] = "Bearer #{token}"
      req['Content-Type'] = 'application/json'
      req.body = JSON.generate(body) if body

      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
      code = response.code.to_i
      raise Error, "#{method.upcase} #{uri.path} failed (HTTP #{code}): #{error_detail(response.body)}" if code >= 400

      response.body.to_s.empty? ? {} : JSON.parse(response.body)
    end

    def build_url(path, params)
      query = params.compact.map { |k, v| "#{URI.encode_www_form_component(k.to_s)}=#{URI.encode_www_form_component(v.to_s)}" }
      url = "#{BASE_URL}/#{path.sub(%r{\A/}, '')}"
      query.empty? ? url : "#{url}?#{query.join('&')}"
    end

    def token
      now = Time.now.to_i
      if @token.nil? || now >= @token_expiry - TOKEN_RENEW_MARGIN_SECONDS
        @token_expiry = now + TOKEN_LIFETIME_SECONDS
        payload = { iss: @issuer_id, iat: now, exp: @token_expiry, aud: 'appstoreconnect-v1' }
        @token = JWT.encode(payload, @key, 'ES256', kid: @key_id)
      end
      @token
    end

    def error_detail(body)
      errors = JSON.parse(body.to_s)['errors'] || []
      details = errors.map { |e| [e['title'], e['detail']].compact.join(': ') }.reject(&:empty?)
      details.empty? ? body.to_s : details.join('; ')
    rescue JSON::ParserError
      body.to_s
    end
  end

  # The release steps, written against any object with Client's get/get_all/post/patch.
  class Release
    # States in which a version can still be edited and submitted.
    EDITABLE_STATES = %w[
      PREPARE_FOR_SUBMISSION DEVELOPER_REJECTED REJECTED METADATA_REJECTED INVALID_BINARY
    ].freeze
    # States in which the version is already with App Review.
    IN_REVIEW_STATES = %w[WAITING_FOR_REVIEW IN_REVIEW].freeze
    # How App Store Connect names the two release choices offered in the workflow.
    RELEASE_TYPES = { 'manual' => 'MANUAL', 'after_approval' => 'AFTER_APPROVAL' }.freeze

    def initialize(client, log: method(:puts), summary: ->(_line) {})
      @client = client
      @log = log
      @summary = summary
    end

    # Copies the App Clip default experience from the latest earlier version.
    def copy_app_clip(version_string)
      version = find_version!(version_string)
      if app_clip_experience(version['id'])
        done("Version #{version_string} already has an App Clip default experience. Nothing to copy.")
        return
      end

      clip = app_clip!
      source_version, template = previous_experience(version_string)
      unless template
        raise Error, "No version before #{version_string} has an App Clip default experience to copy. " \
                     'Set it up once in App Store Connect.'
      end
      @log.call("Copying the App Clip default experience from version #{source_version['attributes']['versionString']}...")

      created = @client.post('v1/appClipDefaultExperiences', {
        data: {
          type: 'appClipDefaultExperiences',
          attributes: { action: template.dig('attributes', 'action') }.compact,
          relationships: {
            appClip: { data: { type: 'appClips', id: clip['id'] } },
            releaseWithAppStoreVersion: { data: { type: 'appStoreVersions', id: version['id'] } },
            appClipDefaultExperienceTemplate: { data: { type: 'appClipDefaultExperiences', id: template['id'] } }
          }
        }
      })['data']

      copy_missing_localizations(template['id'], created['id'])
      copy_review_detail(template['id'], created['id'])
      check_header_images(created['id'])
      done("Copied the App Clip default experience from version " \
           "#{source_version['attributes']['versionString']} to #{version_string}.")
    end

    # Attaches a build, sets the release type and (unless submit is false) submits for review.
    def submit(version_string, build_number: nil, release: 'manual', submit: true)
      release_type = RELEASE_TYPES.fetch(release) { raise Error, "Unknown release choice '#{release}'" }
      app = app!
      version = find_version!(version_string)
      state = version.dig('attributes', 'appStoreState')
      if IN_REVIEW_STATES.include?(state)
        done("Version #{version_string} is already submitted (state: #{state}). Nothing to do.")
        return
      end
      unless EDITABLE_STATES.include?(state)
        raise Error, "Version #{version_string} can't be submitted in state #{state}."
      end

      build = find_build!(app['id'], version_string, build_number)
      build_label = "#{version_string} (#{build.dig('attributes', 'version')})"
      if build.dig('attributes', 'usesNonExemptEncryption').nil?
        raise Error, "Build #{build_label} has no export compliance answer. " \
                     'Answer it in App Store Connect (or set ITSAppUsesNonExemptEncryption in Info.plist).'
      end

      @client.patch("v1/appStoreVersions/#{version['id']}/relationships/build",
                    { data: { type: 'builds', id: build['id'] } })
      @client.patch("v1/appStoreVersions/#{version['id']}", {
        data: { type: 'appStoreVersions', id: version['id'], attributes: { releaseType: release_type } }
      })
      done("Attached build #{build_label} to version #{version_string}; release: #{release_type}.")
      return unless submit

      submission = open_review_submission(app['id'])
      add_version_to_submission(submission['id'], version['id'])
      @client.patch("v1/reviewSubmissions/#{submission['id']}", {
        data: { type: 'reviewSubmissions', id: submission['id'], attributes: { submitted: true } }
      })
      done("Submitted version #{version_string} with build #{build_label} for App Review.")
    end

    private

    def done(line)
      @log.call(line)
      @summary.call(line)
    end

    def app!
      @app ||= @client.get('v1/apps', 'filter[bundleId]' => BUNDLE_ID)['data'].first ||
               raise(Error, "No app with bundle id #{BUNDLE_ID} in App Store Connect.")
    end

    def app_clip!
      @client.get("v1/apps/#{app!['id']}/appClips")['data'].first ||
        raise(Error, 'The app has no App Clip in App Store Connect.')
    end

    def versions
      @versions ||= @client.get_all("v1/apps/#{app!['id']}/appStoreVersions", 'filter[platform]' => PLATFORM)
    end

    def find_version!(version_string)
      versions.find { |v| v.dig('attributes', 'versionString') == version_string } ||
        raise(Error, "Version #{version_string} doesn't exist in App Store Connect. Create it first.")
    end

    def app_clip_experience(version_id)
      @client.get("v1/appStoreVersions/#{version_id}/appClipDefaultExperience")['data']
    rescue Error => e
      # A version with no experience can answer 404 rather than `data: null`.
      raise unless e.message.include?('HTTP 404')

      nil
    end

    # The latest version below version_string that has an App Clip default experience.
    def previous_experience(version_string)
      target = Gem::Version.new(version_string)
      earlier = versions.select { |v| Gem::Version.new(v.dig('attributes', 'versionString')) < target }
      earlier.sort_by { |v| Gem::Version.new(v.dig('attributes', 'versionString')) }.reverse_each do |v|
        experience = app_clip_experience(v['id'])
        return [v, experience] if experience
      end
      [nil, nil]
    end

    def localizations(experience_id)
      @client.get_all("v1/appClipDefaultExperiences/#{experience_id}/appClipDefaultExperienceLocalizations")
    end

    # The template normally brings its localizations along; add any it didn't.
    def copy_missing_localizations(template_id, experience_id)
      present = localizations(experience_id).map { |l| l.dig('attributes', 'locale') }
      localizations(template_id).each do |loc|
        locale = loc.dig('attributes', 'locale')
        next if present.include?(locale)

        @client.post('v1/appClipDefaultExperienceLocalizations', {
          data: {
            type: 'appClipDefaultExperienceLocalizations',
            attributes: { locale: locale, subtitle: loc.dig('attributes', 'subtitle') },
            relationships: {
              appClipDefaultExperience: { data: { type: 'appClipDefaultExperiences', id: experience_id } }
            }
          }
        })
        @log.call("  Added #{locale} subtitle.")
      end
    end

    def review_detail(experience_id)
      @client.get("v1/appClipDefaultExperiences/#{experience_id}/appClipAppStoreReviewDetail")['data']
    rescue Error => e
      raise unless e.message.include?('HTTP 404')

      nil
    end

    # Copies the invocation URLs App Review uses to open the App Clip, if the template didn't.
    def copy_review_detail(template_id, experience_id)
      return if review_detail(experience_id)

      urls = review_detail(template_id)&.dig('attributes', 'invocationUrls')
      return if urls.nil? || urls.empty?

      @client.post('v1/appClipAppStoreReviewDetails', {
        data: {
          type: 'appClipAppStoreReviewDetails',
          attributes: { invocationUrls: urls },
          relationships: {
            appClipDefaultExperience: { data: { type: 'appClipDefaultExperiences', id: experience_id } }
          }
        }
      })
      @log.call("  Added #{urls.length} App Clip invocation URL(s) for App Review.")
    end

    # Header images can't be re-uploaded from here, so only report any that are missing.
    def check_header_images(experience_id)
      localizations(experience_id).each do |loc|
        image = begin
          @client.get("v1/appClipDefaultExperienceLocalizations/#{loc['id']}/appClipHeaderImage")['data']
        rescue Error => e
          raise unless e.message.include?('HTTP 404')

          nil
        end
        next if image

        done("Warning: the #{loc.dig('attributes', 'locale')} App Clip card has no header image. " \
             'Add it in App Store Connect before submitting.')
      end
    end

    def find_build!(app_id, version_string, build_number)
      params = {
        'filter[app]' => app_id,
        'filter[preReleaseVersion.version]' => version_string,
        'filter[preReleaseVersion.platform]' => PLATFORM,
        'filter[processingState]' => 'VALID',
        'filter[expired]' => 'false',
        'filter[version]' => build_number,
        'sort' => '-uploadedDate',
        'limit' => 1
      }
      build = @client.get('v1/builds', params)['data'].first
      return build if build

      which = build_number ? "build #{build_number} of #{version_string}" : "a build of #{version_string}"
      raise Error, "Found no processed, unexpired #{which} in App Store Connect."
    end

    # App Store Connect allows one draft submission per platform; reuse it if there is one.
    def open_review_submission(app_id)
      existing = @client.get('v1/reviewSubmissions', {
        'filter[app]' => app_id, 'filter[platform]' => PLATFORM, 'filter[state]' => 'READY_FOR_REVIEW'
      })['data'].first
      return existing if existing

      @client.post('v1/reviewSubmissions', {
        data: {
          type: 'reviewSubmissions',
          attributes: { platform: PLATFORM },
          relationships: { app: { data: { type: 'apps', id: app_id } } }
        }
      })['data']
    end

    def add_version_to_submission(submission_id, version_id)
      items = @client.get_all("v1/reviewSubmissions/#{submission_id}/items", 'include' => 'appStoreVersion')
      already = items.any? { |i| i.dig('relationships', 'appStoreVersion', 'data', 'id') == version_id }
      others = items.length - (already ? 1 : 0)
      done("Note: the open review submission also holds #{others} other item(s), which go to review too.") if others.positive?
      return if already

      @client.post('v1/reviewSubmissionItems', {
        data: {
          type: 'reviewSubmissionItems',
          relationships: {
            reviewSubmission: { data: { type: 'reviewSubmissions', id: submission_id } },
            appStoreVersion: { data: { type: 'appStoreVersions', id: version_id } }
          }
        }
      })
    end
  end

  def self.main(argv)
    command = argv.shift
    options = { build: nil, release: 'manual', submit: true }
    OptionParser.new do |o|
      o.on('--build N') { |v| options[:build] = v.empty? ? nil : v }
      o.on('--release TYPE') { |v| options[:release] = v }
      o.on('--no-submit') { options[:submit] = false }
    end.parse!(argv)
    version = argv.shift
    unless %w[copy-app-clip submit].include?(command) && version&.match?(/\A\d+(\.\d+){0,2}\z/)
      warn 'Usage: asc_release.rb copy-app-clip VERSION | submit VERSION [--build N] [--release manual|after_approval] [--no-submit]'
      return 2
    end

    %w[ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_FILEPATH].each do |name|
      raise Error, "Set #{name}." if ENV[name].to_s.empty?
    end
    client = Client.new(key_id: ENV['ASC_KEY_ID'], issuer_id: ENV['ASC_ISSUER_ID'],
                        key_path: File.expand_path(ENV['ASC_KEY_FILEPATH']))
    summary_path = ENV['GITHUB_STEP_SUMMARY']
    summary = ->(line) { File.write(summary_path, "#{line}\n", mode: 'a') if summary_path && !summary_path.empty? }
    release = Release.new(client, summary: summary)

    if command == 'copy-app-clip'
      release.copy_app_clip(version)
    else
      release.submit(version, build_number: options[:build], release: options[:release], submit: options[:submit])
    end
    0
  rescue Error => e
    warn(ENV['GITHUB_ACTIONS'] ? "::error::#{e.message}" : "Error: #{e.message}")
    1
  end
end

exit(ASCRelease.main(ARGV.dup)) if $PROGRAM_NAME == __FILE__

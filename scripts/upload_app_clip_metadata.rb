#!/usr/bin/env ruby

require 'jwt'
require 'net/http'
require 'uri'
require 'json'
require 'time'

# Configuration
KEY_ID = ENV['ASC_KEY_ID']
ISSUER_ID = ENV['ASC_ISSUER_ID']
KEY_PATH = File.expand_path(ENV['ASC_KEY_FILEPATH'])
APP_ID = '1543576981' # Heavier app ID from App Store URL
VERSION = ARGV[0] || '1.37.0'

# Locale mapping for App Store Connect API
LOCALES = {
  'en-US' => 'en-US',
  'de-DE' => 'de-DE',
  'es-ES' => 'es-ES',
  'fr-FR' => 'fr-FR',
  'it' => 'it',
  'ja' => 'ja',
  'ko' => 'ko',
  'pt-PT' => 'pt-PT',
  'ro' => 'ro',
  'sv' => 'sv'
}

def generate_token
  private_key = OpenSSL::PKey::EC.new(File.read(KEY_PATH))

  payload = {
    iss: ISSUER_ID,
    exp: Time.now.to_i + 20 * 60, # 20 minutes
    aud: 'appstoreconnect-v1'
  }

  JWT.encode(payload, private_key, 'ES256', kid: KEY_ID)
end

def api_request(method, path, body = nil, token)
  uri = URI("https://api.appstoreconnect.apple.com/#{path}")

  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true

  request = case method
  when :get
    Net::HTTP::Get.new(uri)
  when :post
    Net::HTTP::Post.new(uri)
  when :patch
    Net::HTTP::Patch.new(uri)
  end

  request['Authorization'] = "Bearer #{token}"
  request['Content-Type'] = 'application/json'

  if body
    request.body = body.to_json
  end

  response = http.request(request)

  if response.code.to_i >= 400
    puts "Error: #{response.code} - #{response.body}"
    return nil
  end

  JSON.parse(response.body)
end

def read_subtitle(locale)
  file_path = File.join(__dir__, '..', 'fastlane', 'app_clip_metadata', locale, 'subtitle.txt')
  File.read(file_path).strip if File.exist?(file_path)
end

# Main execution
puts "Generating API token..."
token = generate_token

puts "Finding app with bundle ID..."
# Get the app
response = api_request(:get, "v1/apps?filter[bundleId]=com.strategicinformationservices.Overload", nil, token)
unless response && response['data'] && !response['data'].empty?
  puts "Error: Could not find app"
  exit 1
end

app_id = response['data'][0]['id']
puts "Found app: #{app_id}"

# Get app clips for this app
puts "Finding App Clips..."
response = api_request(:get, "v1/apps/#{app_id}/appClips", nil, token)
unless response && response['data'] && !response['data'].empty?
  puts "Error: Could not find App Clip"
  exit 1
end

app_clip_id = response['data'][0]['id']
puts "Found App Clip: #{app_clip_id}"

# First, get the app store version for this version number
puts "Finding App Store Version #{VERSION}..."
version_response = api_request(:get, "v1/apps/#{app_id}/appStoreVersions?filter[versionString]=#{VERSION}", nil, token)
unless version_response && version_response['data'] && !version_response['data'].empty?
  puts "Error: Could not find App Store Version #{VERSION}"
  exit 1
end

app_store_version_id = version_response['data'][0]['id']
puts "Found App Store Version: #{app_store_version_id}"

# Get app clip default experiences
puts "Finding App Clip default experience for version #{VERSION}..."
response = api_request(:get, "v1/appClips/#{app_clip_id}/appClipDefaultExperiences?include=releaseWithAppStoreVersion", nil, token)
unless response && response['data']
  puts "Error: Could not find App Clip default experiences"
  exit 1
end

puts "Found #{response['data'].length} default experience(s)"

# Find the default experience for this version by checking included data
default_experience = nil

# Look through included data to match by version
if response['included']
  response['data'].each do |exp|
    if exp['relationships'] &&
       exp['relationships']['releaseWithAppStoreVersion'] &&
       exp['relationships']['releaseWithAppStoreVersion']['data']

      release_id = exp['relationships']['releaseWithAppStoreVersion']['data']['id']
      release_data = response['included'].find { |inc| inc['id'] == release_id && inc['type'] == 'appClipAppStoreReviewDetails' }

      if release_data && release_data['relationships'] &&
         release_data['relationships']['appStoreVersion'] &&
         release_data['relationships']['appStoreVersion']['data']

        if release_data['relationships']['appStoreVersion']['data']['id'] == app_store_version_id
          default_experience = exp
          puts "Matched experience by version!"
          break
        end
      end
    end
  end
end

# If we couldn't match by version, just use the first one
unless default_experience
  puts "Using first available default experience"
  default_experience = response['data'][0] if response['data'] && !response['data'].empty?
end

unless default_experience
  # If we couldn't find by version, use the first (and likely only) default experience
  if response['data'].length == 1
    puts "Using the only available default experience (version-specific matching failed)"
    default_experience = response['data'][0]
  else
    puts "Error: Could not find App Clip default experience for version #{VERSION}"
    puts "Found #{response['data'].length} default experiences but couldn't match to version"
    puts "You may need to create the default experience in App Store Connect first"
    exit 1
  end
end

default_experience_id = default_experience['id']
puts "Found default experience: #{default_experience_id}"

# Get existing localizations
puts "Getting App Clip default experience localizations..."
response = api_request(:get, "v1/appClipDefaultExperiences/#{default_experience_id}/appClipDefaultExperienceLocalizations", nil, token)

existing_localizations = {}
if response && response['data']
  response['data'].each do |loc|
    locale = loc['attributes']['locale']
    existing_localizations[locale] = loc['id']
  end
end

# Update or create localizations
puts "\nUpdating App Clip subtitles..."
LOCALES.each do |locale_key, api_locale|
  subtitle = read_subtitle(locale_key)

  unless subtitle
    puts "  ⚠️  #{locale_key}: No subtitle file found, skipping"
    next
  end

  if existing_localizations[api_locale]
    # Update existing localization
    localization_id = existing_localizations[api_locale]
    body = {
      data: {
        type: 'appClipDefaultExperienceLocalizations',
        id: localization_id,
        attributes: {
          subtitle: subtitle
        }
      }
    }

    result = api_request(:patch, "v1/appClipDefaultExperienceLocalizations/#{localization_id}", body, token)
    if result
      puts "  ✅  #{locale_key}: Updated subtitle to \"#{subtitle}\""
    else
      puts "  ❌  #{locale_key}: Failed to update"
    end
  else
    # Create new localization
    body = {
      data: {
        type: 'appClipDefaultExperienceLocalizations',
        attributes: {
          locale: api_locale,
          subtitle: subtitle
        },
        relationships: {
          appClipDefaultExperience: {
            data: {
              type: 'appClipDefaultExperiences',
              id: default_experience_id
            }
          }
        }
      }
    }

    result = api_request(:post, "v1/appClipDefaultExperienceLocalizations", body, token)
    if result
      puts "  ✅  #{locale_key}: Created with subtitle \"#{subtitle}\""
    else
      puts "  ❌  #{locale_key}: Failed to create"
    end
  end
end

puts "\n✅ App Clip metadata upload complete!"

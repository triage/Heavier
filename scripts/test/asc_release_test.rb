# frozen_string_literal: true

# Run with: ruby scripts/test/asc_release_test.rb
require 'minitest/autorun'
require_relative '../asc_release'

# Answers GETs from a table of canned responses and records every write.
class FakeClient
  attr_reader :writes

  def initialize(responses)
    @responses = responses
    @writes = []
  end

  def get(path, _params = {})
    response = @responses.fetch(path) { raise "unexpected GET #{path}" }
    raise ASCRelease::Error, "GET /#{path} failed (HTTP 404): Not found" if response == :not_found

    response
  end

  def get_all(path, params = {})
    get(path, params)['data']
  end

  def post(path, body)
    @writes << [:post, path, body]
    { 'data' => { 'id' => "new-#{@writes.length}" } }
  end

  def patch(path, body)
    @writes << [:patch, path, body]
    {}
  end
end

class ASCReleaseTest < Minitest::Test
  APP = { 'data' => [{ 'id' => 'app1' }] }.freeze

  def version(id, string, state = 'READY_FOR_SALE')
    { 'id' => id, 'attributes' => { 'versionString' => string, 'appStoreState' => state } }
  end

  def release(client)
    ASCRelease::Release.new(client, log: ->(_l) {})
  end

  def base_responses
    {
      'v1/apps' => APP,
      'v1/apps/app1/appClips' => { 'data' => [{ 'id' => 'clip1' }] },
      'v1/apps/app1/appStoreVersions' => {
        'data' => [
          version('v9', '1.9.0'), version('v10', '1.10.0'),
          version('v11', '1.11.0', 'PREPARE_FOR_SUBMISSION')
        ]
      }
    }
  end

  def test_copy_app_clip_uses_latest_earlier_version_by_numeric_order
    client = FakeClient.new(base_responses.merge(
      'v1/appStoreVersions/v11/appClipDefaultExperience' => { 'data' => nil },
      'v1/appStoreVersions/v10/appClipDefaultExperience' => :not_found,
      'v1/appStoreVersions/v9/appClipDefaultExperience' => { 'data' => { 'id' => 'exp9', 'attributes' => { 'action' => 'OPEN' } } },
      'v1/appClipDefaultExperiences/new-1/appClipDefaultExperienceLocalizations' => {
        'data' => [{ 'id' => 'loc-en', 'attributes' => { 'locale' => 'en-US' } }]
      },
      'v1/appClipDefaultExperiences/exp9/appClipDefaultExperienceLocalizations' => {
        'data' => [
          { 'attributes' => { 'locale' => 'en-US', 'subtitle' => 'Log a lift' } },
          { 'attributes' => { 'locale' => 'de-DE', 'subtitle' => 'Satz eintragen' } }
        ]
      },
      'v1/appClipDefaultExperiences/new-1/appClipAppStoreReviewDetail' => :not_found,
      'v1/appClipDefaultExperiences/exp9/appClipAppStoreReviewDetail' => {
        'data' => { 'attributes' => { 'invocationUrls' => ['https://example.com/clip'] } }
      },
      'v1/appClipDefaultExperienceLocalizations/loc-en/appClipHeaderImage' => { 'data' => { 'id' => 'img' } }
    ))

    release(client).copy_app_clip('1.11.0')

    create = client.writes[0]
    assert_equal [:post, 'v1/appClipDefaultExperiences'], create[0, 2]
    rel = create[2][:data][:relationships]
    assert_equal 'exp9', rel[:appClipDefaultExperienceTemplate][:data][:id]
    assert_equal 'v11', rel[:releaseWithAppStoreVersion][:data][:id]
    assert_equal 'clip1', rel[:appClip][:data][:id]
    assert_equal({ action: 'OPEN' }, create[2][:data][:attributes])

    added = client.writes.select { |w| w[1] == 'v1/appClipDefaultExperienceLocalizations' }
    assert_equal ['de-DE'], added.map { |w| w[2][:data][:attributes][:locale] }

    review = client.writes.find { |w| w[1] == 'v1/appClipAppStoreReviewDetails' }
    assert_equal ['https://example.com/clip'], review[2][:data][:attributes][:invocationUrls]
  end

  def test_copy_app_clip_does_nothing_when_version_has_one
    client = FakeClient.new(base_responses.merge(
      'v1/appStoreVersions/v11/appClipDefaultExperience' => { 'data' => { 'id' => 'exp11' } }
    ))
    release(client).copy_app_clip('1.11.0')
    assert_empty client.writes
  end

  def test_copy_app_clip_fails_when_no_earlier_experience
    client = FakeClient.new(base_responses.merge(
      'v1/appStoreVersions/v11/appClipDefaultExperience' => { 'data' => nil },
      'v1/appStoreVersions/v10/appClipDefaultExperience' => { 'data' => nil },
      'v1/appStoreVersions/v9/appClipDefaultExperience' => { 'data' => nil }
    ))
    assert_raises(ASCRelease::Error) { release(client).copy_app_clip('1.11.0') }
    assert_empty client.writes
  end

  def submit_responses(submissions: { 'data' => [] }, build: { 'id' => 'b1', 'attributes' => { 'version' => '42', 'usesNonExemptEncryption' => false } })
    base_responses.merge(
      'v1/builds' => { 'data' => [build].compact },
      'v1/reviewSubmissions' => submissions,
      'v1/reviewSubmissions/new-3/items' => { 'data' => [] },
      'v1/reviewSubmissions/sub1/items' => {
        'data' => [{ 'relationships' => { 'appStoreVersion' => { 'data' => { 'id' => 'v11' } } } }]
      }
    )
  end

  def test_submit_attaches_build_sets_release_and_submits
    client = FakeClient.new(submit_responses)
    release(client).submit('1.11.0', release: 'after_approval')

    paths = client.writes.map { |w| [w[0], w[1]] }
    assert_equal [
      [:patch, 'v1/appStoreVersions/v11/relationships/build'],
      [:patch, 'v1/appStoreVersions/v11'],
      [:post, 'v1/reviewSubmissions'],
      [:post, 'v1/reviewSubmissionItems'],
      [:patch, 'v1/reviewSubmissions/new-3']
    ], paths
    assert_equal 'b1', client.writes[0][2][:data][:id]
    assert_equal 'AFTER_APPROVAL', client.writes[1][2][:data][:attributes][:releaseType]
    assert_equal true, client.writes[4][2][:data][:attributes][:submitted]
  end

  def test_submit_reuses_open_submission_that_already_holds_version
    client = FakeClient.new(submit_responses(submissions: { 'data' => [{ 'id' => 'sub1' }] }))
    release(client).submit('1.11.0')
    assert_equal [:patch, 'v1/reviewSubmissions/sub1'], client.writes.last[0, 2]
    refute(client.writes.any? { |w| w[1] == 'v1/reviewSubmissionItems' })
  end

  def test_submit_without_submitting_stops_after_attaching
    client = FakeClient.new(submit_responses)
    release(client).submit('1.11.0', submit: false)
    assert_equal 2, client.writes.length
    assert_equal 'MANUAL', client.writes[1][2][:data][:attributes][:releaseType]
  end

  def test_submit_fails_without_build
    client = FakeClient.new(submit_responses(build: nil))
    assert_raises(ASCRelease::Error) { release(client).submit('1.11.0', build_number: '7') }
    assert_empty client.writes
  end

  def test_submit_fails_without_export_compliance
    build = { 'id' => 'b1', 'attributes' => { 'version' => '42', 'usesNonExemptEncryption' => nil } }
    client = FakeClient.new(submit_responses(build: build))
    assert_raises(ASCRelease::Error) { release(client).submit('1.11.0') }
    assert_empty client.writes
  end

  def test_submit_skips_version_already_in_review
    responses = submit_responses
    responses['v1/apps/app1/appStoreVersions'] = { 'data' => [version('v11', '1.11.0', 'WAITING_FOR_REVIEW')] }
    client = FakeClient.new(responses)
    release(client).submit('1.11.0')
    assert_empty client.writes
  end

  def test_submit_refuses_released_version
    client = FakeClient.new(submit_responses)
    assert_raises(ASCRelease::Error) { release(client).submit('1.10.0') }
  end
end

#!/usr/bin/env ruby
# Apple buildUploads API. Does not publish metadata, associate a version, or submit App Review.
require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'openssl'
require 'time'
require 'uri'

action, directory, apply = ARGV
abort('Usage: upload.rb upload|status RELEASE_DIRECTORY [--apply]') unless %w[upload status].include?(action) && directory
release = File.expand_path(directory)
manifest = JSON.parse(File.read(File.join(release, 'manifest.json')))
abort('Wrong app or unsigned package') unless manifest['bundleId'] == 'com.atlaspaces.roomy.store' && manifest['signed']
package = File.join(release, manifest.fetch('package'))
abort('Package filename must be a basename') unless File.basename(package) == manifest['package']
abort('Package changed after signing') unless Digest::SHA256.file(package).hexdigest == manifest['sha256']
state_path = File.join(release, 'apple-upload.json')
if action == 'upload' && apply != '--apply'
  puts JSON.pretty_generate(bundleId: manifest['bundleId'], version: manifest['version'], build: manifest['build'],
                            package: File.basename(package), bytes: File.size(package), sha256: manifest['sha256'], uploadAuthorized: false)
  exit 0
end
%w[ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH].each { |name| abort("Missing #{name}") if ENV[name].to_s.empty? }
clock = URI('https://api.appstoreconnect.apple.com/v1/apps?limit=1')
response = Net::HTTP.start(clock.host, clock.port, use_ssl: true, open_timeout: 15, read_timeout: 30) { |h| h.get(clock.request_uri) }
now = Time.httpdate(response.fetch('date')).to_i
key = OpenSSL::PKey::EC.new(File.read(ENV.fetch('ASC_KEY_PATH')))
b64 = ->(value) { Base64.urlsafe_encode64(value, padding: false) }
head = b64.call({ alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT' }.to_json)
payload = b64.call({ iss: ENV.fetch('ASC_ISSUER_ID'), iat: now - 5, exp: now + 1100, aud: 'appstoreconnect-v1' }.to_json)
der = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest("#{head}.#{payload}"))
signature = OpenSSL::ASN1.decode(der).value.map { |i| i.value.to_s(2).rjust(32, "\0") }.join
TOKEN = "#{head}.#{payload}.#{b64.call(signature)}"
def api(method, path, body = nil)
  uri = URI('https://api.appstoreconnect.apple.com' + path)
  klass = { 'GET' => Net::HTTP::Get, 'POST' => Net::HTTP::Post, 'PATCH' => Net::HTTP::Patch }.fetch(method)
  request = klass.new(uri); request['Authorization'] = 'Bearer ' + TOKEN
  if body
    request['Content-Type'] = 'application/json'; request.body = JSON.generate(body)
  end
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 60) { |h| h.request(request) }
  value = JSON.parse(response.body)
  unless response.is_a?(Net::HTTPSuccess)
    abort(JSON.generate(http: response.code.to_i, endpoint: path.split('?')[0], errors: value.fetch('errors', []).map { |e| { code: e['code'], title: e['title'], detail: e['detail'] } }))
  end
  value
end
def persist(path, state)
  temporary = path + '.new'
  File.open(temporary, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |f| f.write(JSON.pretty_generate(state) + "\n"); f.fsync }
  File.rename(temporary, path)
end
query = URI.encode_www_form('filter[bundleId]' => manifest['bundleId'])
apps = api('GET', '/v1/apps?' + query)['data']
abort('Create the macOS app record in App Store Connect first. No upload reservation was created.') unless apps.length == 1
app = apps.first
state = File.exist?(state_path) ? JSON.parse(File.read(state_path)) : { 'appId' => app['id'], 'sha256' => manifest['sha256'] }
abort('Stored upload belongs to another app or package') unless state['appId'] == app['id'] && state['sha256'] == manifest['sha256']
if action == 'upload'
  unless state['uploadId']
    existing_query = URI.encode_www_form('filter[cfBundleShortVersionString]' => manifest['version'], 'filter[cfBundleVersion]' => manifest['build'], 'filter[platform]' => 'MAC_OS')
    existing = api('GET', "/v1/apps/#{app['id']}/buildUploads?#{existing_query}")['data']
    abort('This version/build already has an upload. Inspect its state before creating another reservation.') unless existing.empty?
    upload = api('POST', '/v1/buildUploads', data: { type: 'buildUploads', attributes: {
      cfBundleShortVersionString: manifest['version'], cfBundleVersion: manifest['build'], platform: 'MAC_OS'
    }, relationships: { app: { data: { type: 'apps', id: app['id'] } } } })['data']
    state['uploadId'] = upload['id']; persist(state_path, state)
  end
  upload_id = state['uploadId']
  unless state['fileId']
    file = api('POST', '/v1/buildUploadFiles', data: { type: 'buildUploadFiles', attributes: {
      assetType: 'ASSET', fileName: File.basename(package), fileSize: File.size(package), uti: 'com.apple.pkg'
    }, relationships: { buildUpload: { data: { type: 'buildUploads', id: upload_id } } } })['data']
    state['fileId'] = file['id']; persist(state_path, state)
  end
  file = api('GET', "/v1/buildUploadFiles/#{state['fileId']}")['data']
  abort('Apple rejected this upload file; inspect its delivery state before retrying') if file.dig('attributes', 'assetDeliveryState', 'state') == 'FAILED'
  unless %w[UPLOAD_COMPLETE COMPLETE].include?(file.dig('attributes', 'assetDeliveryState', 'state'))
    bytes = File.binread(package)
    operations = file.dig('attributes', 'uploadOperations').to_a.sort_by { |op| op['offset'] }
    cursor = 0
    operations.each do |operation|
      abort('Unexpected upload range') unless operation['offset'] == cursor && operation['length'] > 0 && cursor + operation['length'] <= bytes.bytesize
      cursor += operation['length']
    end
    abort('Incomplete upload operation list') unless cursor == bytes.bytesize
    operations.each do |operation|
      uri = URI(operation.fetch('url'))
      abort('Upload requires an HTTPS PUT URL') unless uri.scheme == 'https' && !uri.userinfo && operation['method'] == 'PUT'
      request = Net::HTTP::Put.new(uri)
      operation.fetch('requestHeaders', []).each { |h| request[h.fetch('name')] = h.fetch('value') }
      # Never forward the Apple API bearer token to a presigned asset endpoint.
      abort('Unexpected bearer header in asset operation') if request['Authorization']&.start_with?('Bearer ')
      request.body = bytes.byteslice(operation['offset'], operation['length'])
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 60) { |h| h.request(request) }
      abort("Asset upload failed: HTTP #{response.code}; endpoint credentials were not logged") unless response.is_a?(Net::HTTPSuccess)
      puts "Uploaded #{operation['length']} bytes"
    end
    api('PATCH', "/v1/buildUploadFiles/#{state['fileId']}", data: { type: 'buildUploadFiles', id: state['fileId'], attributes: {
      uploaded: true, sourceFileChecksums: { file: { algorithm: 'MD5', hash: Digest::MD5.file(package).hexdigest } }
    } })
  end
end
abort('No upload has been created yet') unless state['uploadId']
result = api('GET', "/v1/buildUploads/#{state['uploadId']}?include=build")
record = result['data']
state['state'] = record.dig('attributes', 'state')
state['buildId'] = record.dig('relationships', 'build', 'data', 'id')
state['build'] = result.fetch('included', []).find { |item| item['type'] == 'builds' }&.fetch('attributes', nil)&.select { |key, _| %w[version processingState uploadedDate].include?(key) }
if state['fileId']
  delivered = api('GET', "/v1/buildUploadFiles/#{state['fileId']}")['data']['attributes']
  state['fileState'] = delivered['assetDeliveryState']
  checksum = delivered.dig('sourceFileChecksums', 'file')
  if checksum && checksum['hash']
    expected = case checksum['algorithm']
               when 'MD5' then Digest::MD5.file(package).hexdigest
               when 'SHA_256' then state['sha256']
               else abort('Apple returned an unsupported file checksum algorithm')
               end
    abort('Apple file checksum does not match the signed local package') unless checksum['hash'].downcase == expected
    state['fileChecksumVerified'] = true
  end
end
persist(state_path, state)
puts JSON.pretty_generate(state)

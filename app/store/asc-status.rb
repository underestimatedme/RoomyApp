#!/usr/bin/env ruby
# Read-only App Store inventory. Credentials are supplied through the operator's environment.
require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'time'
require 'uri'

%w[ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH].each { |name| abort("Missing #{name}") if ENV[name].to_s.empty? }
def b64(value)
  Base64.urlsafe_encode64(value, padding: false)
end
key = OpenSSL::PKey::EC.new(File.read(ENV.fetch('ASC_KEY_PATH')))
# Use the authenticated service's HTTPS Date header; never modify the operator's system clock.
clock_uri = URI('https://api.appstoreconnect.apple.com/v1/apps?limit=1')
clock_response = Net::HTTP.start(clock_uri.host, clock_uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30) { |http| http.get(clock_uri.request_uri) }
abort('Apple response has no clock reference') unless clock_response['date']
now = Time.httpdate(clock_response['date']).to_i
head = b64({ alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT' }.to_json)
payload = b64({ iss: ENV.fetch('ASC_ISSUER_ID'), iat: now - 5, exp: now + 900, aud: 'appstoreconnect-v1' }.to_json)
signature = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest("#{head}.#{payload}"))
raw = OpenSSL::ASN1.decode(signature).value.map { |i| i.value.to_s(2).rjust(32, "\0") }.join
token = "#{head}.#{payload}.#{b64(raw)}"
bundle = ENV.fetch('ASC_BUNDLE_ID', 'com.atlaspaces.roomy.store')
queries = {
  apps: ['/v1/apps', { 'filter[bundleId]' => bundle }],
  bundleIds: ['/v1/bundleIds', { 'filter[identifier]' => bundle }],
  certificates: ['/v1/certificates', { 'filter[certificateType]' => 'DISTRIBUTION,MAC_APP_DISTRIBUTION,MAC_INSTALLER_DISTRIBUTION' }],
  profiles: ['/v1/profiles', { 'filter[profileType]' => 'MAC_APP_STORE', 'limit' => '200' }]
}
result = { bundleId: bundle, mutationsPerformed: false, localClockOffsetSeconds: Time.now.to_i - now }
queries.each do |name, (path, parameters)|
  uri = URI('https://api.appstoreconnect.apple.com' + path + '?' + URI.encode_www_form(parameters))
  request = Net::HTTP::Get.new(uri); request['Authorization'] = 'Bearer ' + token
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30) { |http| http.request(request) }
  body = JSON.parse(response.body)
  result[name] = { http: response.code.to_i }
  if response.is_a?(Net::HTTPSuccess)
    rows = body.fetch('data', [])
    rows = rows.select { |row| row.dig('attributes', 'name').to_s.downcase.include?('roomy') } if name == :profiles
    result[name][:records] = rows.map do |row|
      attributes = row['attributes'].select { |k, _| %w[name bundleId identifier platform certificateType expirationDate profileState].include?(k) }
      { id: row['id'], attributes: attributes }
    end
  else
    result[name][:errors] = body.fetch('errors', []).map { |e| { code: e['code'], title: e['title'] } }
  end
end
puts JSON.pretty_generate(result)

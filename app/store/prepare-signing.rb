#!/usr/bin/env ruby
# Prepare only this target's App Store signing resources. Never revoke existing certificates or profiles.
require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'net/http'
require 'open3'
require 'openssl'
require 'securerandom'
require 'time'
require 'uri'

abort('Pass --apply to register Roomy Store and prepare signing; no changes were made.') unless ARGV == ['--apply']
%w[ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH ROOMY_STORE_TEAM_ID].each { |name| abort("Missing #{name}") if ENV[name].to_s.empty? }
BUNDLE = 'com.atlaspaces.roomy.store'
TEAM = ENV.fetch('ROOMY_STORE_TEAM_ID')
ROOT = File.expand_path('..', __dir__)
OUTPUT = File.join(ROOT, 'build/app-store/signing')
FileUtils.mkdir_p(OUTPUT, mode: 0o700); File.chmod(0o700, OUTPUT)
File.umask(0o077)
def run(*args)
  stdout, stderr, status = Open3.capture3(*args)
  abort("#{args.first} failed: #{stderr}") unless status.success?
  stdout
end
key = OpenSSL::PKey::EC.new(File.read(ENV.fetch('ASC_KEY_PATH')))
clock_uri = URI('https://api.appstoreconnect.apple.com/v1/apps?limit=1')
response = Net::HTTP.start(clock_uri.host, clock_uri.port, use_ssl: true) { |h| h.get(clock_uri.request_uri) }
now = Time.httpdate(response.fetch('date')).to_i
encode = ->(value) { Base64.urlsafe_encode64(value, padding: false) }
head = encode.call({ alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT' }.to_json)
payload = encode.call({ iss: ENV.fetch('ASC_ISSUER_ID'), iat: now - 5, exp: now + 1100, aud: 'appstoreconnect-v1' }.to_json)
der = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest("#{head}.#{payload}"))
raw = OpenSSL::ASN1.decode(der).value.map { |i| i.value.to_s(2).rjust(32, "\0") }.join
TOKEN = "#{head}.#{payload}.#{encode.call(raw)}"
def api(method, path, body = nil)
  uri = URI('https://api.appstoreconnect.apple.com' + path)
  request = (method == 'POST' ? Net::HTTP::Post : Net::HTTP::Get).new(uri)
  request['Authorization'] = 'Bearer ' + TOKEN
  if body
    request['Content-Type'] = 'application/json'; request.body = JSON.generate(body)
  end
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 45) { |h| h.request(request) }
  data = JSON.parse(response.body)
  unless response.is_a?(Net::HTTPSuccess)
    abort(JSON.generate(action: path.split('?')[0], http: response.code.to_i, errors: data.fetch('errors', []).map { |e| { code: e['code'], title: e['title'], detail: e['detail'] } }))
  end
  data
end
query = ->(values) { URI.encode_www_form(values) }
bundles = api('GET', '/v1/bundleIds?' + query.call('filter[identifier]' => BUNDLE))['data']
bundle = bundles.first || api('POST', '/v1/bundleIds', data: { type: 'bundleIds', attributes: { identifier: BUNDLE, name: 'Roomy Mac App Store', platform: 'MAC_OS' } })['data']
puts 'Roomy Store bundle identifier verified'
local_identities = run('security', 'find-identity', '-v')
certificates = api('GET', '/v1/certificates?limit=200')['data']
distribution = certificates.find do |item|
  next false unless %w[DISTRIBUTION MAC_APP_DISTRIBUTION].include?(item.dig('attributes', 'certificateType'))
  digest = Digest::SHA1.hexdigest(Base64.decode64(item.dig('attributes', 'certificateContent'))).upcase
  local_identities.lines.any? { |line| line.include?(digest) && line.include?("(#{TEAM})") }
end
abort('No local application distribution private key matches the Apple account; existing keys were not modified.') unless distribution
installer = certificates.find do |item|
  next false unless item.dig('attributes', 'certificateType') == 'MAC_INSTALLER_DISTRIBUTION'
  digest = Digest::SHA1.hexdigest(Base64.decode64(item.dig('attributes', 'certificateContent'))).upcase
  local_identities.include?(digest)
end
created = false
unless installer
  private_path = File.join(OUTPUT, 'installer-private.key')
  csr_path = File.join(OUTPUT, 'installer.csr')
  certificate_path = File.join(OUTPUT, 'installer.cer')
  if File.exist?(private_path) || File.exist?(csr_path)
    abort('A pending installer CSR already exists; inspect it before requesting another certificate.')
  end
  run('openssl', 'genrsa', '-out', private_path, '2048')
  run('openssl', 'req', '-new', '-key', private_path, '-out', csr_path, '-subj', '/CN=Roomy Store Installer')
  installer = api('POST', '/v1/certificates', data: { type: 'certificates', attributes: { certificateType: 'MAC_INSTALLER_DISTRIBUTION', csrContent: File.read(csr_path) } })['data']
  File.binwrite(certificate_path, Base64.decode64(installer.dig('attributes', 'certificateContent')))
  pem_path = File.join(OUTPUT, 'installer.pem')
  p12_path = File.join(OUTPUT, 'installer.p12')
  password_path = File.join(OUTPUT, 'installer-p12-password')
  password = SecureRandom.hex(32)
  File.write(password_path, password)
  run('/usr/bin/openssl', 'x509', '-inform', 'DER', '-in', certificate_path, '-out', pem_path)
  run('/usr/bin/openssl', 'pkcs12', '-export', '-inkey', private_path, '-in', pem_path, '-out', p12_path, '-passout', 'file:' + password_path)
  run('security', 'import', p12_path, '-k', File.expand_path('~/Library/Keychains/login.keychain-db'), '-f', 'pkcs12', '-P', password, '-T', '/usr/bin/productbuild')
  created = true
  local_identities = run('security', 'find-identity', '-v')
end
installer_digest = Digest::SHA1.hexdigest(Base64.decode64(installer.dig('attributes', 'certificateContent'))).upcase
installer_line = local_identities.lines.find { |line| line.include?(installer_digest) }
abort('Installer certificate private key is not available locally; no existing identity was replaced.') unless installer_line
installer_identity = installer_line[/"(.*)"/, 1]
distribution_digest = Digest::SHA1.hexdigest(Base64.decode64(distribution.dig('attributes', 'certificateContent'))).upcase
application_identity = local_identities.lines.find { |line| line.include?(distribution_digest) }[/"(.*)"/, 1]
profiles = api('GET', '/v1/profiles?' + query.call('filter[profileType]' => 'MAC_APP_STORE', 'limit' => '200', 'include' => 'bundleId,certificates'))['data']
profile = profiles.find do |item|
  item.dig('attributes', 'profileState') == 'ACTIVE' && item.dig('relationships', 'bundleId', 'data', 'id') == bundle['id'] &&
    item.dig('relationships', 'certificates', 'data').to_a.any? { |certificate| certificate['id'] == distribution['id'] }
end
profile ||= api('POST', '/v1/profiles', data: { type: 'profiles', attributes: { name: 'Roomy Store Mac App Store', profileType: 'MAC_APP_STORE' },
  relationships: { bundleId: { data: { type: 'bundleIds', id: bundle['id'] } }, certificates: { data: [{ type: 'certificates', id: distribution['id'] }] } } })['data']
profile_path = File.join(OUTPUT, 'RoomyStore.provisionprofile')
File.binwrite(profile_path, Base64.decode64(profile.dig('attributes', 'profileContent')))
result = { bundleId: BUNDLE, bundleResourceId: bundle['id'], team: TEAM, applicationIdentity: application_identity,
           installerIdentity: installer_identity, installerCertificateCreated: created, profile: profile_path, profileId: profile['id'] }
File.write(File.join(OUTPUT, 'signing.json'), JSON.pretty_generate(result) + "\n")
puts JSON.pretty_generate(result)

# frozen_string_literal: true

# キーチェーン内に同名の Developer ID 証明書が複数ある場合、
# 有効期限が最も新しい証明書の SHA-1 フィンガープリントを返すスクリプト。

require "open3"
require "openssl"

name = ARGV.fetch(0)
identity_list, identity_status = Open3.capture2(
  "/usr/bin/security", "find-identity", "-v", "-p", "codesigning"
)
abort "署名証明書一覧の取得に失敗しました" unless identity_status.success?

fingerprints = identity_list.lines.grep(/"#{Regexp.escape(name)}"/).map do |line|
  line[/\b[0-9A-F]{40}\b/]
end.compact

certificates, certificate_status = Open3.capture2(
  "/usr/bin/security", "find-certificate", "-a", "-c", name, "-p"
)
abort "#{name} の証明書データ取得に失敗しました" unless certificate_status.success?

matches = certificates.scan(/-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----/m).map do |pem|
  certificate = OpenSSL::X509::Certificate.new(pem)
  fingerprint = OpenSSL::Digest::SHA1.hexdigest(certificate.to_der).upcase
  [certificate.not_after, fingerprint] if fingerprints.include?(fingerprint)
end.compact

newest = matches.max_by(&:first)
abort "#{name} に対応する有効な署名証明書が見つかりません" unless newest

puts newest.last

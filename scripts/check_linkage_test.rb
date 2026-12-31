# Tests the TLS part of scripts/check_linkage.sh with recorded library lists.
# A fake compiler writes each list where the binary would be, and fake ldd and
# nm read it back, so every way the check can fail runs in a second.
#
# usage: ruby scripts/check_linkage_test.rb
# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

SCRIPT = File.expand_path("check_linkage.sh", __dir__)
CONFLICT = "-Duse_openssl and -Dwithout_openssl contradict each other. " \
           "Drop -Duse_openssl to serve TLS on Beryl, which needs no OpenSSL."
BASE = %w[linux-vdso.so.1 libm.so.6 libc.so.6].freeze
SSL = "libssl.so.3"
CRYPTO = "libcrypto.so.3"

COMPILER = <<"BASH"
#!/usr/bin/env bash
if [[ " $* " == *" --no-codegen "* ]]; then
  echo "$FAKE_CONFLICT"
  exit "$FAKE_CONFLICT_STATUS"
fi
while [ $# -gt 0 ]; do
  case "$1" in
    -Duse_openssl) libraries=$FAKE_OPENSSL_APP ;;
    -o) output=$2 ;;
  esac
  shift
done
printf "%s" "${libraries-$FAKE_DEFAULT_APP}" > "$output"
BASH

def write_program(folder, name, body)
  path = File.join(folder, name)
  File.write(path, body)
  FileUtils.chmod(0o755, path)
  path
end

# Runs the check on the given facts and returns its output and exit status.
def run_check(default_app: BASE, openssl_app: BASE + [SSL, CRYPTO], symbols: "", nm_status: 0, list_status: 0, conflict: CONFLICT, conflict_status: 1)
  Dir.mktmpdir do |folder|
    compiler = write_program(folder, "fake-crystal", COMPILER)
    write_program(folder, "uname", "#!/bin/sh\necho Linux\n")
    write_program(folder, "ldd", "#!/bin/sh\ncat \"$1\"\nexit \"$LIST_STATUS\"\n")
    write_program(folder, "nm", "#!/bin/sh\necho \"$FAKE_SYMBOLS\"\nexit \"$NM_STATUS\"\n")
    environment = {
      "PATH" => "#{folder}:#{ENV.fetch("PATH")}", "CRYSTAL" => compiler, "TLS_CRYSTAL" => compiler,
      "FAKE_DEFAULT_APP" => default_app.map { |name| "#{name}\n" }.join,
      "FAKE_OPENSSL_APP" => openssl_app.map { |name| "#{name}\n" }.join,
      "NM_STATUS" => nm_status.to_s, "LIST_STATUS" => list_status.to_s,
      "FAKE_SYMBOLS" => symbols, "FAKE_CONFLICT" => conflict, "FAKE_CONFLICT_STATUS" => conflict_status.to_s
    }
    Open3.capture2e(environment, "bash", SCRIPT, File.join(folder, "out"), "--tls-only")
  end
end

class CheckLinkageTest < Minitest::Test
  LEAKED = "FAIL: expected the default HTTPS app to link without libssl or libcrypto"

  def test_both_builds_as_they_should_be_pass_and_end_the_run
    output, status = run_check
    assert status.success?, output
    assert_includes output.lines.last, CONFLICT
  end

  def test_a_default_app_that_reaches_openssl_fails
    assert_refused LEAKED, default_app: BASE + [SSL]
    assert_refused LEAKED, default_app: BASE + [CRYPTO]
    assert_refused LEAKED, symbols: "0000 T SSL_new"
  end

  def test_an_inspection_failure_refuses_even_plausible_output
    assert_refused "FAIL: nm could not inspect", nm_status: 2
    assert_refused "FAIL: could not list libraries", list_status: 2
  end

  def test_an_empty_library_list_fails
    assert_refused LEAKED, default_app: []
  end

  def test_a_fallback_without_either_library_fails
    assert_refused "is missing libssl", openssl_app: BASE + [CRYPTO]
    assert_refused "is missing libcrypto", openssl_app: BASE + [SSL]
  end

  def test_contradicting_flags_must_stop_the_build_for_the_stated_reason
    assert_refused "FAIL: contradictory TLS flags compiled", conflict_status: 0
    assert_refused "ok: -Duse_openssl HTTPS app links both", conflict: "another error"
  end

  private

  def assert_refused(expected_text, **facts)
    output, status = run_check(**facts)
    refute status.success?, output
    assert_includes output, expected_text
  end
end

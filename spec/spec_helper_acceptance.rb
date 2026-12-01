# frozen_string_literal: true

# Acceptance tests: run the real `puppet device` against a real NITRO API
# (NetScaler CPX, VPX or MPX) and check the result with plain NITRO calls.
#
# The endpoint comes from the environment; without NETSCALER_HOST and
# NETSCALER_PASSWORD every example is skipped:
#
#   NETSCALER_HOST, NETSCALER_PORT, NETSCALER_USER (nsroot),
#   NETSCALER_PASSWORD, NETSCALER_SSL (true), NETSCALER_SSL_VERIFY (true),
#   NETSCALER_CA_FILE, NETSCALER_ALLOW_SAVE (no: the nsconfig_save examples
#   save the appliance configuration, run them on lab appliances only),
#   NETSCALER_KEEP (no: keep each example's directory, credentials included),
#   NETSCALER_BREAK_LOCK (no: take over the appliance from a run that is
#   gone), NETSCALER_READ_ONLY (no: only the read-only examples, no lock or
#   sweep, and any HTTP request but GET refused: for production appliances), NETSCALER_REQUIRED (no: fail instead of skipping when the endpoint
#   is not set; the rake tasks set it)
#
# Every object the tests create is named puppetacc_* and, when it has an
# address, uses 198.51.100.0/24 (TEST-NET-2). Before each example and at the
# end, the suite deletes leftovers matching both (names are case-insensitive
# in NITRO); it never touches anything else. One run at a time per
# appliance: a run holds a lock object (server puppetacc_lock) meanwhile.

require 'erb'
require 'fileutils'
require 'ipaddr'
require 'json'
require 'net/http'
require 'open3'
require 'openssl'
require 'socket'
require 'tmpdir'

module NetscalerAcceptance
  # Distinctive: the sweep deletes what matches it
  PREFIX = 'puppetacc_'
  SUBNET = IPAddr.new('198.51.100.0/24')
  # Server held by the run using the appliance (never swept)
  LOCK = 'puppetacc_lock'
  LOCK_ADDRESS = '198.51.100.254'
  TARGET = 'acc-ns'
  # NITRO types the scenarios create, with their name attribute, in deletion order
  SWEEP = [%w[csvserver name], %w[lbvserver name], %w[servicegroup servicegroupname], %w[service name],
           %w[lbmonitor monitorname], %w[server name],].freeze
  # What a swept servicegroup is bound to (deleting it would silently unbind
  # it), with the attribute naming the bound object
  BOUND = { 'servicegroup' => [%w[servicegroupbindings vservername]] }.freeze
  # NITRO refuses to delete a monitor that is still bound
  MONITOR_BOUND = 2131
  # NITRO errorcodes meaning "no such object", whatever the HTTP status (the
  # list of Puppet::Transport::Netscaler::NOT_FOUND_CODES, kept separate: this
  # client checks the module, it does not use it)
  NOT_FOUND_CODES = [258, 344, 351, 461, 462, 463, 1367, 1540].freeze
  # Address attribute of the swept types that have one
  ADDRESS = { 'csvserver' => 'ipv46', 'lbvserver' => 'ipv46', 'service' => 'ipaddress', 'server' => 'ipaddress' }.freeze

  class << self
    # Whether this process holds the appliance (and swept it)
    attr_accessor :used
    # Whether the nsconfig_save examples saved the configuration
    attr_accessor :saved
  end

  module_function

  def env(name, default = nil)
    value = ENV.fetch("NETSCALER_#{name}", nil)
    (value.nil? || value.empty?) ? default : value
  end

  def flag(name, default)
    value = env(name)
    return default if value.nil?

    !%w[false no 0].include?(value.downcase)
  end

  def configured?
    !env('HOST').nil? && !env('PASSWORD').nil?
  end

  def allow_save?
    flag('ALLOW_SAVE', false)
  end

  def read_only?
    flag('READ_ONLY', false)
  end

  # Refuses any HTTP request but GET (see get_only.rb)
  GET_ONLY = File.expand_path('acceptance/get_only.rb', __dir__)

  # WebMock (loaded by spec_helper.rb when the unit specs run in the same
  # process) blocks real HTTP: lift it while the block runs
  def real_http
    WebMock.disable! if defined?(WebMock)
    yield
  ensure
    WebMock.enable! if defined?(WebMock)
  end

  # A NITRO client for the block, closed afterwards
  def with_nitro
    nitro = Nitro.new
    yield nitro
  ensure
    nitro&.close
  end

  def test_address?(value)
    SUBNET.include?(IPAddr.new(value.to_s))
  rescue IPAddr::Error
    false
  end

  # connection_info of the netscaler transport
  def connection(prefetch: true)
    ssl = flag('SSL', true)
    {
      host: env('HOST'),
      port: Integer(env('PORT', ssl ? 443 : 80)),
      user: env('USER', 'nsroot'),
      password: env('PASSWORD'),
      ssl: ssl,
      ssl_verify: flag('SSL_VERIFY', true),
      ca_file: env('CA_FILE'),
      prefetch: prefetch,
    }.compact
  end

  # Replaces the password wherever it could appear in Puppet's output
  def redact(text)
    password = env('PASSWORD')
    return text if password.nil?

    [password, ERB::Util.url_encode(password)].uniq.reduce(text) { |acc, elem| acc.gsub(elem, '[REDACTED]') }
  end

  # Minimal NITRO client, independent of the module under test
  class Nitro
    def initialize(info = NetscalerAcceptance.connection)
      @info = info
    end

    # The record(s) of a GET, nil when NITRO says it does not exist
    def get(path)
      response = request(Net::HTTP::Get, path)
      return nil if missing?(response)

      body = parse(response, path)
      body[path.split(%r{[/?]}).first]
    end

    def delete(path)
      response = request(Net::HTTP::Delete, path)
      return if missing?(response)

      parse(response, path)
    end

    # Records of a type named with the test prefix and, for the types that
    # have an address, addressed in the test subnet
    def leftovers(type, attribute = 'name')
      Array(get(type)).select do |record|
        name = record[attribute].to_s.downcase
        next false unless name.start_with?(PREFIX) && name != LOCK

        ADDRESS[type].nil? || NetscalerAcceptance.test_address?(record[ADDRESS[type]])
      end
    end

    # Deletes the test objects (see leftovers) of the types the scenarios
    # use. Deleting an entity removes its bindings, so the referencing types
    # go first.
    def sweep
      SWEEP.each do |type, key|
        leftovers(type, key).each do |record|
          # Servicegroups and monitors have no address to tell a test object
          # from a hand-made one: leave those bound to other objects alone
          next warn("Not sweeping #{type} #{record[key]}: bound to objects that are not the tests'") if foreign?(type, record[key])

          args = (type == 'lbmonitor') ? "?args=type:#{esc(record['type'])}" : ''
          path = "#{type}/#{esc(record[key])}#{args}"
          response = request(Net::HTTP::Delete, path)
          next if response.is_a?(Net::HTTPSuccess) || missing?(response)
          # The test servicegroups are gone by now: still bound means bound
          # to objects that are not the tests' (NITRO unbinds nothing)
          next warn("Not sweeping #{type} #{record[key]}: bound to objects that are not the tests'") if errorcode(response) == MONITOR_BOUND

          parse(response, path)
        end
      end
    end

    # Takes the appliance for this run, as two runs would sweep each other's
    # objects: creates the lock server, which NITRO refuses to create twice
    def lock
      delete("server/#{LOCK}") if NetscalerAcceptance.flag('BREAK_LOCK', false)
      owner = "acceptance run on #{Socket.gethostname}, pid #{Process.pid}, since #{Time.now.utc.strftime('%FT%TZ')}"
      response = request(Net::HTTP::Post, 'server', { 'server' => { 'name' => LOCK, 'ipaddress' => LOCK_ADDRESS, 'comment' => owner } })
      return if response.is_a?(Net::HTTPSuccess)

      holder = Array(get("server/#{LOCK}")).first
      parse(response, 'server') unless holder # another NITRO error: raise it
      raise "#{@info[:host]} is used by another acceptance run (#{holder['comment']}). If that run is gone, " \
            "delete server #{LOCK} or set NETSCALER_BREAK_LOCK=yes"
    end

    def unlock
      delete("server/#{LOCK}")
    end

    # Saves the running configuration
    def save_config
      parse(request(Net::HTTP::Post, 'nsconfig?action=save', { 'nsconfig' => {} }), 'nsconfig?action=save')
    end

    def esc(value)
      ERB::Util.url_encode(value)
    end

    # Closes the connection (one per client)
    def close
      @http.finish if @http&.started?
      @http = nil
    end

    private

    def missing?(response)
      return true if response.code == '404'
      return false if response.is_a?(Net::HTTPSuccess)

      NOT_FOUND_CODES.include?(errorcode(response))
    end

    def errorcode(response)
      JSON.parse(response.body.to_s)['errorcode']
    rescue JSON::ParserError
      nil
    end

    # Whether the object is bound to objects not named with the test prefix
    def foreign?(type, name)
      BOUND.fetch(type, []).any? do |binding, attribute|
        Array(get("#{binding}/#{esc(name)}")).any? { |b| b[attribute] && !b[attribute].to_s.downcase.start_with?(PREFIX) }
      end
    end

    def request(klass, path, body = nil)
      req = klass.new("/nitro/v1/config/#{path}")
      req['X-NITRO-USER'] = @info[:user]
      req['X-NITRO-PASS'] = @info[:password]
      req['Accept'] = 'application/json'
      if body
        req['Content-Type'] = 'application/json'
        req.body = JSON.generate(body)
      end
      http.request(req)
    end

    def http
      @http ||= Net::HTTP.new(@info[:host], @info[:port]).tap do |h|
        h.use_ssl = @info[:ssl]
        h.verify_mode = @info[:ssl_verify] ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
        h.ca_file = @info[:ca_file] if @info[:ca_file]
        h.start
      end
    end

    def parse(response, path)
      body = response.body.to_s.empty? ? {} : JSON.parse(response.body)
      raise "NITRO #{path}: HTTP #{response.code} #{body['message']}" unless response.is_a?(Net::HTTPSuccess)

      body
    end
  end

  # Runs `puppet device` against the endpoint, in a throwaway confdir and
  # vardir, with this repository as the netscaler module
  class Device
    # Directory of the device, nil until it is used
    attr_reader :dir

    # legacy: use the puppetlabs-netscaler URL in device.conf instead of a
    # HOCON connection file
    def initialize(prefetch: true, legacy: false)
      @info = NetscalerAcceptance.connection(prefetch: prefetch)
      @legacy = legacy
    end

    # NETSCALER_KEEP=yes keeps the directory for debugging
    def cleanup
      return unless @dir

      if NetscalerAcceptance.flag('KEEP', false)
        warn "NETSCALER_KEEP: kept #{@dir}"
      else
        FileUtils.rm_rf(@dir)
      end
    end

    # Applies the manifest; returns [status, output], status being the run
    # report's (changed, unchanged, failed) or 'error' when puppet itself
    # failed. `puppet device --apply` ignores --detailed-exitcodes (its inner
    # `puppet apply` does not get the option) and exits 0 even when resources
    # fail, so the report is the only reliable outcome.
    def apply(manifest)
      prepare
      path = File.join(@dir, 'manifest.pp')
      File.write(path, manifest)
      report = File.join(@dir, 'var', 'devices', TARGET, 'state', 'last_run_report.yaml')
      FileUtils.rm_f(report)
      exitstatus, output = run('--apply', path)
      return ['error', output] unless exitstatus.zero? && File.exist?(report)

      # Top level key of a YAML document tagged as a Ruby object: read it
      # without deserialising Puppet classes
      [File.read(report)[%r{^status: (\w+)$}, 1] || 'error', output]
    end

    # The device facts, as a Hash: the JSON document puppet prints on stdout
    # (log messages, e.g. warnings, may surround it)
    def facts
      status, output, stdout = run('--facts')
      document = stdout[%r{^\{$.*^\}$}m]
      raise "puppet device --facts failed (#{status}):\n#{output}" unless status.zero? && document

      JSON.parse(document)
    end

    # Returns [exit status, stdout and stderr, stdout]
    def run(*args)
      prepare
      command = [*puppet, 'device', '--confdir', File.join(@dir, 'conf'), '--vardir', File.join(@dir, 'var'),
                 '--codedir', File.join(@dir, 'code'), '--modulepath', File.join(@dir, 'modules'),
                 '--deviceconfig', File.join(@dir, 'device.conf'), '--target', TARGET, '--logdest', 'console', *args,]
      stdout, stderr, status = Open3.capture3(environment, *command)
      # exitstatus is nil when a signal killed puppet
      [status.exitstatus || -1, NetscalerAcceptance.redact(stdout + stderr), NetscalerAcceptance.redact(stdout)]
    end

    private

    # Creates the directory, the module link and the device configuration on
    # first use: an example skipped before using its device (e.g. without an
    # endpoint) builds no URL and writes no credentials
    def prepare
      return if @dir

      @dir = Dir.mktmpdir('netscaler-acceptance')
      modules = File.join(@dir, 'modules')
      FileUtils.mkdir_p([modules, File.join(@dir, 'home', '.puppetlabs', 'opt', 'puppet')])
      File.symlink(File.expand_path('..', __dir__), File.join(modules, 'netscaler'))
      write_secret('device.conf', "[#{TARGET}]\ntype netscaler\nurl #{@legacy ? legacy_url : "file://#{connection_file}"}\n")
    end

    # The legacy URL has no ca_file option (neither had puppetlabs-netscaler's):
    # the transport then verifies against OpenSSL's default store, so trust
    # the CA there, as a proxy using that URL has to
    def environment
      env = { 'HOME' => File.join(@dir, 'home') }
      env['SSL_CERT_FILE'] = @info[:ca_file] if @legacy && @info[:ca_file]
      env['RUBYOPT'] = "#{ENV.fetch('RUBYOPT', nil)} -r#{GET_ONLY}".strip if NetscalerAcceptance.read_only?
      env
    end

    # PUPPET_BIN overrides how puppet is started (e.g. "bundle exec puppet")
    def puppet
      return ENV['PUPPET_BIN'].split if ENV['PUPPET_BIN']

      gem = Gem.loaded_specs.key?('openvox') ? 'openvox' : 'puppet'
      [RbConfig.ruby, Gem.bin_path(gem, 'puppet')]
    end

    # HOCON accepts JSON
    def connection_file
      write_secret('acc-ns.conf', JSON.pretty_generate(@info))
    end

    def legacy_url
      query = [("ssl_verify=#{@info[:ssl_verify]}" if @info[:ssl]), "prefetch=#{@info[:prefetch]}"].compact.join('&')
      userinfo = "#{ERB::Util.url_encode(@info[:user])}:#{ERB::Util.url_encode(@info[:password])}"
      # An IPv6 address needs brackets in a URL
      host = (@info[:host].include?(':') && !@info[:host].start_with?('[')) ? "[#{@info[:host]}]" : @info[:host]
      "#{@info[:ssl] ? 'https' : 'http'}://#{userinfo}@#{host}:#{@info[:port]}/nitro/v1/?#{query}"
    end

    def write_secret(name, content)
      path = File.join(@dir, name)
      File.open(path, 'w', 0o600) { |f| f.write(content) }
      path
    end
  end

  # Helpers available in the examples
  module Helpers
    def nitro
      @nitro ||= NetscalerAcceptance::Nitro.new
    end

    # Applies the manifest and expects the given run status (changed,
    # unchanged or failed); the output is shown on failure
    def apply_on_device(device, manifest, expected:)
      status, output = device.apply(manifest)
      expect(status).to eq(expected), "puppet device run #{status}, expected #{expected}:\n#{output}"
      output
    end

    # Applies twice: changes, then nothing left to change
    def converge(device, manifest)
      apply_on_device(device, manifest, expected: 'changed')
      apply_on_device(device, manifest, expected: 'unchanged')
    end
  end
end

# The hooks only apply to spec/acceptance: a plain `rspec` also loads the
# unit specs in the same process
RSpec.configure do |config|
  config.define_derived_metadata(file_path: %r{/spec/acceptance/}) { |metadata| metadata[:acceptance] = true }
  config.include NetscalerAcceptance::Helpers, :acceptance

  if NetscalerAcceptance.configured? && NetscalerAcceptance.read_only?
    # Production appliances: nothing may change, so no lock and no sweep.
    # The guard is loaded inside real_http, where Net::HTTP is the real class
    # even while WebMock (unit specs in the same process) has replaced it, so
    # it wraps the real class whenever WebMock swaps it
    config.around(:each, :acceptance) do |example|
      NetscalerAcceptance.real_http do
        require NetscalerAcceptance::GET_ONLY
        example.run
      end
    end
    config.before(:each, :acceptance) do |example|
      skip 'NETSCALER_READ_ONLY: this example changes the appliance' unless example.metadata[:read_only]
    end
  elsif NetscalerAcceptance.configured?
    config.around(:each, :acceptance) { |example| NetscalerAcceptance.real_http { example.run } }
    # Each example starts from a clean appliance, even after a failure; the
    # first one takes the appliance (every example fails while another run
    # holds it)
    config.before(:each, :acceptance) do
      unless NetscalerAcceptance.used
        NetscalerAcceptance.with_nitro(&:lock)
        NetscalerAcceptance.used = true
      end
      NetscalerAcceptance.with_nitro(&:sweep)
    end
    config.after(:each, :acceptance) { @nitro&.close }
    config.after(:suite) do
      next unless NetscalerAcceptance.used

      NetscalerAcceptance.real_http do
        NetscalerAcceptance.with_nitro do |nitro|
          begin
            nitro.sweep
          ensure
            # Never leave the lock behind, even when the sweep fails
            nitro.unlock
          end
          # The configuration was saved with the lock in it; not after a
          # failed sweep, which would save the leftovers
          nitro.save_config if NetscalerAcceptance.saved
        end
      end
    end
  elsif NetscalerAcceptance.flag('REQUIRED', false)
    # A rake task asked for an endpoint: an empty one must not pass as a skip
    config.before(:each, :acceptance) { raise 'NETSCALER_HOST or NETSCALER_PASSWORD is empty' }
  else
    config.before(:each, :acceptance) { skip 'Set NETSCALER_HOST and NETSCALER_PASSWORD to run the acceptance tests' }
  end
end

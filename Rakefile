# frozen_string_literal: true

begin
  require 'voxpupuli/test/rake'
rescue LoadError
  # only available if gem group test is installed
end

begin
  require 'voxpupuli/release/rake_tasks'
rescue LoadError
  # only available if gem group releases is installed
else
  GCGConfig.user = 'bigon'
  GCGConfig.project = 'puppet-netscaler'
end

begin
  require 'rspec/core/rake_task'
rescue LoadError
  # only available if gem group test is installed
else
  desc 'Run the acceptance tests against the NITRO endpoint of the NETSCALER_* variables (see README)'
  RSpec::Core::RakeTask.new(:acceptance) do |t|
    t.pattern = 'spec/acceptance/**/*_spec.rb'
  end
end

# Runs spec/acceptance (or SPEC) in VoxBox, as the calling user (puppet run
# as root would manage User[puppet]). Secrets only travel through the
# environment: never on a command line, and not with rake's sh, which prints
# the environment on failure.
# Same reading as the acceptance helper: set and not false/no/0
def acceptance_flag?(name)
  value = ENV.fetch(name, '')
  !value.empty? && !%w[false no 0].include?(value.downcase)
end

def acceptance_in_voxbox(env, podman_args)
  image = ENV.fetch('VOXBOX', 'ghcr.io/voxpupuli/voxbox:10.1.1-openvox8')
  keep = []
  if acceptance_flag?('NETSCALER_KEEP')
    # The kept directories (credentials included) land in .acceptance/
    FileUtils.mkdir_p('.acceptance', mode: 0o700)
    keep = ['-e', 'NETSCALER_KEEP=yes', '-e', 'TMPDIR=/repo/.acceptance']
  end
  ok = system(env, 'podman', 'run', '--rm', '--userns=keep-id', "--user=#{Process.uid}:#{Process.gid}",
              '-v', "#{Dir.pwd}:/repo:Z", '-w', '/repo', '-e', 'HOME=/tmp', '-e', 'NETSCALER_REQUIRED=yes', *keep, *podman_args,
              '-e', "SPEC=#{ENV.fetch('SPEC', 'spec/acceptance')}", '--entrypoint', 'sh', image, '-c', 'bundle exec rspec $SPEC')
  abort 'Acceptance tests failed' unless ok
end

desc 'Run the acceptance tests in VoxBox against a local NetScaler CPX container (CPX=netscaler-cpx-test)'
task 'acceptance:cpx' do
  cpx = ENV.fetch('CPX', 'netscaler-cpx-test')
  # VoxBox joins the CPX's network; from there the CPX serves NITRO over
  # HTTPS on 9443, with a certificate valid for no address (no verification)
  network, address = IO.popen(['podman', 'inspect', '--type', 'container', cpx, '--format',
                               '{{range $n, $s := .NetworkSettings.Networks}}{{$n}} {{$s.IPAddress}} {{end}}'], &:read).split
  abort "Cannot find the network of #{cpx}; is it running?" if address.to_s.empty?

  # nsroot's password is generated in the container, unless it was changed
  password = ENV.fetch('NETSCALER_PASSWORD', '')
  password = IO.popen(['podman', 'exec', cpx, 'cat', '/var/deviceinfo/random_id'], &:read).strip if password.empty?
  abort "Cannot read the nsroot password of #{cpx}" if password.empty?

  acceptance_in_voxbox({ 'NETSCALER_PASSWORD' => password },
                       ["--network=#{network}", '-e', 'NETSCALER_PASSWORD', '-e', "NETSCALER_HOST=#{address}",
                        '-e', 'NETSCALER_PORT=9443', '-e', 'NETSCALER_SSL_VERIFY=false', '-e', 'NETSCALER_ALLOW_SAVE=yes',
                        *(ENV.key?('NETSCALER_BREAK_LOCK') ? ['-e', 'NETSCALER_BREAK_LOCK'] : []),])
end

desc 'Run the acceptance tests in VoxBox against the appliance of the NETSCALER_* variables (see README)'
task 'acceptance:remote' do
  abort 'Set NETSCALER_HOST and NETSCALER_PASSWORD' if ENV.fetch('NETSCALER_HOST', '').empty? || ENV.fetch('NETSCALER_PASSWORD', '').empty?

  # Passed by name: the values stay in the environment
  args = %w[HOST PORT USER PASSWORD SSL SSL_VERIFY ALLOW_SAVE BREAK_LOCK READ_ONLY].select { |v| ENV.key?("NETSCALER_#{v}") }.flat_map { |v| ['-e', "NETSCALER_#{v}"] }
  ca = ENV.fetch('NETSCALER_CA_FILE', '')
  copy = nil
  unless ca.empty?
    # Relative to where rake was started, not to the Rakefile
    ca = File.expand_path(ca, Rake.original_dir)
    abort "NETSCALER_CA_FILE: no file #{ca}" unless File.file?(ca)
    # Copied into the repository's mount, which is labelled for the container
    # (:Z), rather than mounted itself: with SELinux enforcing the container
    # could not read it, and relabelling it (:z) would change the label of a
    # file that may belong to the system (e.g. under /etc/pki)
    FileUtils.mkdir_p('.acceptance', mode: 0o700)
    copy = File.join('.acceptance', "ca-#{Process.pid}.pem")
    FileUtils.cp(ca, copy)
    args += ['-e', "NETSCALER_CA_FILE=/repo/#{copy}"]
  end
  args << "--network=#{ENV['VOXBOX_NETWORK']}" if ENV['VOXBOX_NETWORK']
  begin
    acceptance_in_voxbox({}, args)
  ensure
    FileUtils.rm_f(copy) if copy
  end
end

desc 'Regenerate the nitro_* types/providers (OAS=nitro-oas/config REST=nitro-rest/html/config)'
task :generate do
  oas = File.expand_path(ENV.fetch('OAS') { abort 'Set OAS=/path/to/extracted/nitro-oas/config' })
  rest = File.expand_path(ENV.fetch('REST') { abort 'Set REST=/path/to/extracted/nitro-rest/html/config' })
  ruby 'tools/generate.rb', oas, rest, 'tools/resources.yaml', '.'
end

desc 'Compare a NITRO release with the committed nitro_* definitions (OAS=nitro-oas/config REST=nitro-rest/html/config)'
task 'generate:diff' do
  oas = File.expand_path(ENV.fetch('OAS') { abort 'Set OAS=/path/to/extracted/nitro-oas/config' })
  rest = File.expand_path(ENV.fetch('REST') { abort 'Set REST=/path/to/extracted/nitro-rest/html/config' })
  ruby 'tools/generate.rb', '--diff', oas, rest, 'tools/resources.yaml', '.'
end

desc 'Regenerate the netscaler_* compatibility types from lib/puppet_x/netscaler/compat_definitions.rb'
task 'generate:compat' do
  ruby 'tools/generate_compat.rb', '.'
end

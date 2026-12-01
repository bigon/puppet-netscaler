# frozen_string_literal: true

require 'spec_helper_acceptance'

# examples/legacy.pp on a real appliance: netscaler_* types and the
# puppetlabs-netscaler device.conf URL
describe 'a puppetlabs-netscaler manifest with the netscaler_* types' do
  # referrers: ensure of the resources referring to the lbvserver (its
  # binding and the csvserver)
  def manifest(ensure_value: 'present', referrers: ensure_value, comments: 'This is a comment')
    <<~PP
      netscaler_server { 'puppetacc_server1':
        ensure  => #{ensure_value},
        address => '198.51.100.21',
      }
      netscaler_service { 'puppetacc_service1':
        ensure      => #{ensure_value},
        server_name => 'puppetacc_server1',
        port        => '80',
        protocol    => 'HTTP',
        comments    => '#{comments}',
      }
      netscaler_lbvserver { 'puppetacc_lbvserver1':
        ensure       => #{ensure_value},
        service_type => 'HTTP',
        ip_address   => '198.51.100.22',
        port         => '8080',
        state        => true,
      }
      netscaler_lbvserver_service_binding { 'puppetacc_lbvserver1/puppetacc_service1':
        ensure => #{referrers},
        weight => '100',
      }
      netscaler_csvserver { 'puppetacc_csvserver1':
        ensure            => #{referrers},
        service_type      => 'HTTP',
        state             => true,
        ip_address        => '198.51.100.23',
        port              => '8080',
        default_lbvserver => 'puppetacc_lbvserver1',
      }
    PP
  end

  [true, false].each do |prefetch|
    context "with prefetch #{prefetch}" do
      let(:device) { NetscalerAcceptance::Device.new(prefetch: prefetch, legacy: true) }

      after { device.cleanup }

      it 'creates, changes and removes it, idempotently' do
        converge(device, manifest)
        expect(nitro.get('server/puppetacc_server1').first).to include('ipaddress' => '198.51.100.21')
        expect(nitro.get('service/puppetacc_service1').first).to include(
          'servername' => 'puppetacc_server1', 'port' => 80, 'servicetype' => 'HTTP', 'comment' => 'This is a comment',
        )
        expect(nitro.get('lbvserver/puppetacc_lbvserver1').first).to include('ipv46' => '198.51.100.22', 'port' => 8080)
        expect(nitro.get('lbvserver_service_binding/puppetacc_lbvserver1').map { |b| [b['servicename'], b['weight'].to_i] })
          .to eq([['puppetacc_service1', 100]])
        expect(nitro.get('csvserver_lbvserver_binding/puppetacc_csvserver1').map { |b| b['lbvserver'] }).to eq(['puppetacc_lbvserver1'])

        converge(device, manifest(comments: 'Changed'))
        expect(nitro.get('service/puppetacc_service1').first['comment']).to eq('Changed')

        # Referrers first: see the single run example below
        converge(device, manifest(referrers: 'absent'))
        expect(nitro.leftovers('csvserver')).to be_empty
        expect(nitro.get('lbvserver_service_binding/puppetacc_lbvserver1')).to be_nil
        converge(device, manifest(ensure_value: 'absent'))
        %w[lbvserver service server].each { |type| expect(nitro.leftovers(type)).to be_empty }
      end

      # Known limitation: Puppet does not reverse autorequires for
      # ensure => absent, so the lbvserver is deleted before the csvserver
      # using it as default_lbvserver. Fails loudly when that changes, either
      # way.
      it 'cannot remove it in a single run' do
        apply_on_device(device, manifest, expected: 'changed')
        output = apply_on_device(device, manifest(ensure_value: 'absent'), expected: 'failed')
        expect(output).to match(%r{netscaler_lbvserver\[puppetacc_lbvserver1\]: Deleting: Failed.*errorcode 1409}), output
      end
    end
  end
end

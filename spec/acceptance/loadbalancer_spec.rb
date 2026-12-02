# frozen_string_literal: true

require 'spec_helper_acceptance'

# examples/loadbalancer.pp on a real appliance, nitro_* types
describe 'a load balancer with the nitro_* types' do
  # entities/bindings: ensure of the entities and of the bindings
  def manifest(entities: 'present', bindings: entities, lbmethod: 'LEASTCONNECTION', weight: 10)
    <<~PP
      nitro_server { 'puppetacc_web1':
        ensure    => #{entities},
        ipaddress => '198.51.100.11',
      }

      nitro_server { 'puppetacc_web2':
        ensure    => #{entities},
        ipaddress => '198.51.100.12',
      }

      nitro_lbmonitor { 'puppetacc_http-health':
        ensure      => #{entities},
        type        => 'HTTP',
        httprequest => 'GET /health',
        respcode    => ['200'],
        interval    => 5,
      }

      nitro_servicegroup { 'puppetacc_sg_web':
        ensure      => #{entities},
        servicetype => 'HTTP',
      }

      ['puppetacc_web1', 'puppetacc_web2'].each |$srv| {
        nitro_servicegroup_servicegroupmember_binding { "puppetacc_sg_web/${srv}:80":
          ensure => #{bindings},
          weight => #{weight},
        }
      }

      nitro_servicegroup_lbmonitor_binding { 'puppetacc_sg_web/puppetacc_http-health':
        ensure => #{bindings},
      }

      nitro_lbvserver { 'puppetacc_vs_web':
        ensure      => #{entities},
        servicetype => 'HTTP',
        ipv46       => '198.51.100.10',
        port        => 80,
        lbmethod    => '#{lbmethod}',
        state       => 'ENABLED',
      }

      nitro_lbvserver_servicegroup_binding { 'puppetacc_vs_web/puppetacc_sg_web':
        ensure => #{bindings},
      }
    PP
  end

  [true, false].each do |prefetch|
    context "with prefetch #{prefetch}" do
      let(:device) { NetscalerAcceptance::Device.new(prefetch: prefetch) }

      after { device.cleanup }

      it 'creates, changes and removes it, idempotently' do
        converge(device, manifest)
        expect(nitro.get('lbvserver/puppetacc_vs_web').first).to include(
          'servicetype' => 'HTTP', 'ipv46' => '198.51.100.10', 'port' => 80, 'lbmethod' => 'LEASTCONNECTION',
        )
        members = nitro.get('servicegroup_servicegroupmember_binding/puppetacc_sg_web')
        expect(members.map { |m| [m['servername'], m['port'], m['weight'].to_i] })
          .to contain_exactly(['puppetacc_web1', 80, 10], ['puppetacc_web2', 80, 10])
        expect(nitro.get('servicegroup_lbmonitor_binding/puppetacc_sg_web').map { |b| b['monitor_name'] }).to eq(['puppetacc_http-health'])
        expect(nitro.get('lbvserver_servicegroup_binding/puppetacc_vs_web').map { |b| b['servicegroupname'] }).to eq(['puppetacc_sg_web'])

        # NITRO cannot modify a binding: the weight change rebinds the members
        converge(device, manifest(lbmethod: 'ROUNDROBIN', weight: 20))
        expect(nitro.get('lbvserver/puppetacc_vs_web').first['lbmethod']).to eq('ROUNDROBIN')
        expect(nitro.get('servicegroup_servicegroupmember_binding/puppetacc_sg_web').map { |m| m['weight'].to_i }).to eq([20, 20])

        # In one run: the bindings go before the entities they bind (NITRO
        # refuses to delete a bound monitor)
        converge(device, manifest(entities: 'absent'))
        expect(nitro.get('lbvserver/puppetacc_vs_web')).to be_nil
        expect(nitro.get('servicegroup/puppetacc_sg_web')).to be_nil
        expect(nitro.get('lbmonitor/puppetacc_http-health')).to be_nil
        expect(nitro.leftovers('server')).to be_empty
      end

      it 'removes the bindings alone, keeping the entities' do
        apply_on_device(device, manifest, expected: 'changed')
        converge(device, manifest(bindings: 'absent'))
        expect(nitro.get('servicegroup_servicegroupmember_binding/puppetacc_sg_web')).to be_nil
        expect(nitro.get('servicegroup_lbmonitor_binding/puppetacc_sg_web')).to be_nil
        expect(nitro.get('lbvserver_servicegroup_binding/puppetacc_vs_web')).to be_nil
        expect(nitro.get('lbmonitor/puppetacc_http-health')).not_to be_nil
      end
    end
  end
end

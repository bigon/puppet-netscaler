# frozen_string_literal: true

require 'spec_helper_acceptance'

# Saves the appliance configuration: only with NETSCALER_ALLOW_SAVE=yes
describe 'nsconfig_save' do
  let(:device) { NetscalerAcceptance::Device.new }

  before do
    skip 'Set NETSCALER_ALLOW_SAVE=yes to let the tests save the configuration' unless NetscalerAcceptance.allow_save?
    NetscalerAcceptance.saved = true
  end

  after do |example|
    device.cleanup
    # A failure may leave the test server in the saved configuration. Only
    # with NETSCALER_ALLOW_SAVE and while this run holds the appliance: a
    # failing global hook (e.g. another run holds the lock) skips the before
    # hook above, not this one.
    if example.exception && NetscalerAcceptance.allow_save? && NetscalerAcceptance.used
      nitro.sweep
      nitro.save_config
    end
  end

  def manifest(ensure_value)
    <<~PP
      nitro_server { 'puppetacc_saved':
        ensure    => #{ensure_value},
        ipaddress => '198.51.100.31',
      }
      nsconfig_save { 'running': }
    PP
  end

  def last_save
    nitro.get('nsconfig')['lastconfigsavetime']
  end

  # NITRO reports the save time to the second
  def apply_after_a_second(manifest, expected:)
    sleep 1.1
    apply_on_device(device, manifest, expected: expected)
  end

  it 'saves after a change only' do
    before = last_save
    apply_after_a_second(manifest('present'), expected: 'changed')
    saved = last_save
    expect(saved).not_to eq(before)

    apply_after_a_second(manifest('present'), expected: 'unchanged')
    expect(last_save).to eq(saved)

    # Leaves the saved configuration without the test object
    apply_after_a_second(manifest('absent'), expected: 'changed')
    expect(last_save).not_to eq(saved)
  end
end

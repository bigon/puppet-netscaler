# frozen_string_literal: true

require 'spec_helper_acceptance'

# Only reads: also runs with NETSCALER_READ_ONLY=yes
describe 'puppet device --facts', :read_only do
  let(:device) { NetscalerAcceptance::Device.new }

  after { device.cleanup }

  it 'reports the structured and the legacy facts' do
    facts = device.facts
    values = facts.fetch('values', facts)
    expect(values['os']).to include('name' => 'NetScaler', 'family' => 'NetScaler')
    expect(values['netscaler']).to include('version')
    expect(values['networking']).to be_a(Hash)
    expect(values['operatingsystem']).to eq('Netscaler')
  end
end

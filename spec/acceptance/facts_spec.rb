# frozen_string_literal: true

require 'spec_helper_acceptance'

describe 'puppet device --facts' do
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

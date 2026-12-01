# frozen_string_literal: true

# Loaded with NETSCALER_READ_ONLY=yes, in the test runner and in every
# `puppet device` process (RUBYOPT=-r): refuses any HTTP request but GET, so
# a read-only run cannot change the appliance, whatever the code under test
# does.
require 'net/http'

module NetscalerAcceptance
  # Prepended to Net::HTTP
  module GetOnly
    def request(req, body = nil, &block)
      raise "NETSCALER_READ_ONLY: refused #{req.method} #{req.path.split('?').first}" unless req.method == 'GET'

      super
    end
  end
end

Net::HTTP.prepend(NetscalerAcceptance::GetOnly)

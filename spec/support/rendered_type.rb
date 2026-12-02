# frozen_string_literal: true

require 'tmpdir'

# Loads a type file rendered by a generator and returns the definition it
# passes to register_type, without registering the type
module RenderedType
  def load_rendered_type(code, type)
    registered = nil
    allow(Puppet::ResourceApi).to receive(:register_type) { |definition| registered = definition }
    # Nothing is registered: the code after register_type (ordering, get
    # cache opt-out) must not autoload the type
    fake_type = Class.new do
      def self.autorequire(*); end

      def self.autobefore(*); end
    end
    allow(Puppet::Type).to receive(:type).with(type).and_return(fake_type)
    # Laid out like lib/, for the require_relative of puppet_x
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'puppet', 'type'))
      File.symlink(File.expand_path('../../lib/puppet_x', __dir__), File.join(dir, 'puppet_x'))
      path = File.join(dir, 'puppet', 'type', "#{type}.rb")
      File.write(path, code)
      load path
    end
    registered
  end
end

RSpec.configure do |c|
  c.include RenderedType
end

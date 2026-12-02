# frozen_string_literal: true

module PuppetX
  module Netscaler
    # Automatic ordering between a resource and the NetScaler objects it refers
    # to (a binding's entities, a vserver's backup vserver...): created after
    # them, removed before them. NITRO refuses to delete an object that is still
    # referred to (e.g. errorcode 2131 for a bound monitor, 1409 for the default
    # lbvserver of a csvserver), and Puppet's automatic relationships do not
    # depend on ensure: a plain autorequire would delete the referred object
    # first.
    #
    # Only the referring resource's ensure decides: removed, it goes first;
    # otherwise the objects it refers to go first. As for any automatic
    # relationship, an explicit one in the manifest wins.
    module Ordering
      # references: { target type => proc returning the referred names },
      # evaluated on the resource like an autorequire block (nil and nested
      # arrays allowed)
      def self.register(type, references)
        references.each do |target, names|
          type.autorequire(target) { Ordering.removing?(self) ? [] : Ordering.names(self, names) }
          type.autobefore(target) { Ordering.removing?(self) ? Ordering.names(self, names) : [] }
        end
      end

      def self.removing?(resource)
        resource.class.validattr?(:ensure) && resource[:ensure].to_s == 'absent'
      end

      def self.names(resource, names)
        Array(resource.instance_eval(&names)).flatten.compact
      end
    end
  end
end

# netscaler

Manage NetScaler (Citrix ADC) configuration with Puppet through the NITRO REST
API (`/nitro/v1/config`).

This module is a NITRO-based successor of
[puppetlabs-netscaler](https://github.com/puppetlabs/puppetlabs-netscaler): it
has the same module name and the same `netscaler` device type. It is a drop-in
replacement for the 16 load balancing, content switching and SSL types of
puppetlabs-netscaler (`netscaler_server`, `netscaler_lbvserver`, ..., see
[Available types](#available-types)); its other types have no equivalent yet.

The module has two layers:

* **`nitro_*` types** are generated from the official NITRO OpenAPI
  specification (firmware 14.1-73.58). Type and attribute names map 1:1 onto
  the NITRO API, so the NITRO reference documentation applies directly.
* **`netscaler_*` types** are a compatibility layer for manifests written for
  [puppetlabs-netscaler](https://github.com/puppetlabs/puppetlabs-netscaler).
  They keep the old type names, attribute names and value spellings, and run on
  the same engine as the `nitro_*` types.

Everything runs through `puppet device` (or Bolt/agentless runs using the
`netscaler` transport). The client uses only the Ruby standard library, so you
don't need to install any extra gem on the proxy agent.

## Setup

On the proxy agent, declare the device in `device.conf`:

```ini
[ns01.example.com]
type netscaler
url file:///etc/puppetlabs/puppet/devices/ns01.example.com.conf
```

Then put the connection info in that file (HOCON or JSON):

```hocon
host: ns01.example.com
user: nsroot
password: secret
# port: 443            # default 443, or 80 when ssl is false
# ssl: true
# ssl_verify: true
# ca_file: /etc/pki/tls/certs/netscaler-ca.pem
# timeout: 60
# prefetch: true       # list each NITRO type once per run instead of one GET per object
```

For migrations, the legacy puppetlabs-netscaler URL form is still accepted:
`url https://nsroot:secret@ns01.example.com/nitro/v1/`. Options can be passed as
query parameters (`?ssl_verify=false&prefetch=false`).

With `ssl: false` the NITRO credentials travel in clear text, and with
`ssl_verify: false` whoever can intercept the connection can read them:
each run warns about it. Like any Net::HTTP client, the transport goes
through the HTTP proxy set in the proxy agent's environment, as
puppetlabs-netscaler did: `http_proxy`, for HTTPS too (`https_proxy` is not
read). The `ssl: false` warning names it. Add the appliance to `no_proxy` to
reach it directly.

Run `puppet device -v --target ns01.example.com`, sign the certificate, and
classify the node `ns01.example.com` like any other node.

## Usage

```puppet
nitro_server { 'web1':
  ipaddress => '10.0.10.11',
}

nitro_servicegroup { 'sg_web':
  servicetype => 'HTTP',
}

# Title: <servicegroupname>/<servername>:<port>
nitro_servicegroup_servicegroupmember_binding { 'sg_web/web1:80':
  weight => 10,
}

nitro_lbvserver { 'vs_web':
  servicetype => 'HTTP',
  ipv46       => '192.0.2.10',
  port        => 80,
  lbmethod    => 'LEASTCONNECTION',
  state       => 'ENABLED',
}

# Title: <name>/<servicegroupname>
nitro_lbvserver_servicegroup_binding { 'vs_web/sg_web': }

# Save the running configuration when this run changed something
nsconfig_save { 'running': }
```

See [examples/](examples/) for complete manifests, including a legacy one.

`puppet device --resource nitro_lbvserver --target ns01.example.com` lists the
existing objects in Puppet DSL.

### Facts

The device reports Puppet 8 style structured facts:

| Fact | Example |
|---|---|
| `os.name`, `os.family` | `NetScaler` |
| `os.release.full`, `.major`, `.minor` | `14.1-73.58`, `14`, `1` |
| `networking.hostname`, `.ip`, `.netmask`, `.mac` | NSIP, netmask and MAC of the first data interface |
| `netscaler.version` | full NITRO version string |
| `netscaler.hardware`, `.serialnumber`, `.systemtype`, `.primaryip`, `.timezone` | |

For compatibility, it also reports the flat facts of puppetlabs-netscaler,
unchanged: `operatingsystem` (spelled `Netscaler`, as the old module did),
`version`, `ipaddress`, `netmask`, `macaddress`, `systemtype`, `primaryip`,
`timezone`, `lastconfigchangedtime`, `lastconfigsavetime`, `systemtime`,
`cpuusage`, `memuseinmb`, `numcpus` and `starttime`. They are deprecated: use
the structured facts in new code, for example
`$facts['os']['name'] == 'NetScaler'`.

Facts the NITRO user is not allowed to read are left out instead of failing
the run. So are the counters the appliance reports as unavailable
(`4294967295`), e.g. `cpuusage` on some virtual appliances.

### Semantics

* **Only attributes set in the manifest are managed.** Defaults on the
  appliance are never unset behind your back.
* **Create-only attributes** (for example `servicetype`, `port` or `td` on a
  vserver) are `init_only`. Changing them fails with an explicit error instead
  of silently recreating the object.
* **`state`** (`ENABLED`/`DISABLED`) is applied with the NITRO enable and
  disable actions. On `nitro_server`, `nitro_service` and
  `nitro_servicegroup`, `delay` and `graceful` are passed along when
  disabling. So are `servicename`/`servicegroupname` on `nitro_lbmonitor`
  and `servername`/`port` on `nitro_servicegroup`.
* **Bindings** take composite titles (`<bound-to>/<bound>`). NITRO cannot
  modify a binding in place, so a changed binding attribute (for example
  `weight`) is unbound and bound again.
* **Servicegroup members by IP address**: members are bound by server name.
  For a member known only by its address, declare a server named after it
  and bind that name:
  `nitro_server { '10.0.0.5': ipaddress => '10.0.0.5' }` and
  `nitro_servicegroup_servicegroupmember_binding { 'sg_web/10.0.0.5:80': }`.
  This is the server NITRO creates itself when a member is added by IP; write
  an IPv6 address in the compressed lower-case form NITRO returns.
* **Lists** (for example `nitro_lbmonitor` `respcode`) are unordered sets in
  NITRO: they are compared sorted, so a different order is not a change.
  The exception is `nitro_lbvserver` `persistavpno` (`netscaler_lbvserver`
  `persist_avp_no`), nested AVP numbers listed from parent to child: its
  order is kept and compared.
* **IP addresses** (for example `ipaddress`, `ipv46`, `ippattern`/`ipmask`,
  `lbmonitor` `destip`, and their `netscaler_*` counterparts such as
  `netscaler_server` `address`) are compared in the form NITRO returns them:
  IPv6 compressed and in lower case (`2001:DB8:0::1` is `2001:db8::1`), IPv4
  without leading zeros (`010.0.0.1` is `10.0.0.1`, NITRO reads them as
  decimal). Another spelling of the same address is not a change, and the
  canonical form is what is sent. Domain names and other values are left as
  is. Names stay text: a server NITRO creates on its own for an IP (a
  service or a service group member given by `ip`) is named after the
  canonical form, so refer to it by that name.
* **Attributes NITRO does not return** are sent but never compared, so
  changing only such an attribute does not update an existing object. They
  are the secrets (`lbmonitor` `password`, `secondarypassword` and `radkey`,
  `sslcertkey` `passplain`), `sslcertkey` `password`, `nodomaincheck` and
  `bundle`, `service` `ip`, `service`/`servicegroup` `monitor_name_svc`,
  `servicegroup` `dup_weight`, `server` `domainresolvenow`, `lbmonitor`
  `servicename`/`servicegroupname`, and `delay`/`graceful`.
* **Secrets accept `Sensitive`**: `lbmonitor` `password`, `secondarypassword`,
  `radkey`, `snmpcommunity` and `secureargs`, `sslcertkey` `passplain`, and their
  `netscaler_*` counterparts. Their values are redacted in logs, reports and
  debug output, also when given as a plain String. Wrapping them in
  `Sensitive()` also marks them as sensitive when the catalog is compiled.
* **`sslcertkey`**: a change to `cert`/`key` is applied with
  `update ssl certkey` (the NITRO `update` action). `linkcertkeyname` uses the
  `link` action.
* **`sslvserver`** is a settings object: it has no `ensure`, and it exists as
  soon as its SSL vserver exists.
* **Cipher bindings**: `nitro_sslvserver_sslciphersuite_binding` binds a cipher
  group, a predefined alias (such as `DEFAULT`) or an individual cipher to an
  SSL vserver.
* **Ordering**: bindings are applied after the entities they bind, and a
  service after its server, without explicit `require`. This works across both
  families: a `nitro_*` binding waits for a `netscaler_*` vserver and the other
  way round. Entities follow what they name too: a vserver its backup and
  push vservers, a service or service group the monitor named in
  `monitor_name_svc`, a certificate the one it links to. The compat types
  keep the autorequires of puppetlabs-netscaler and add those of their
  `nitro_*` type. Removal goes the other way: a resource with
  `ensure => absent` is removed before what it refers to (a binding before
  its monitor, a content switching vserver before its default lbvserver), as
  NITRO refuses to delete an object still referred to, so a whole load
  balancer can be removed in one run. An explicit relationship in the
  manifest wins over this automatic ordering.
* **Prefetch**: with `prefetch: true` (the default), each NITRO type is listed
  once per run (`GET /config/<type>`, or `?bulkbindings=yes` for bindings),
  and every lookup, including "does not exist yet", is answered from that
  listing. A change Puppet makes refreshes the listing of that type. If the
  NITRO user may not list a whole type, that type falls back to one GET per
  object. Set `prefetch: false` for a device to always use one GET per
  object, for example when it holds many objects of which Puppet manages few.
* **Attributes that only apply to some objects**: declare them only where
  they apply. Some lbvserver attributes only apply to some vservers:
  - `netmask` and `v6netmasklen` (compat: `lb_method_netmask`,
    `lb_method_ipv6_mask_length`) apply to the DESTINATIONIPHASH and
    SOURCEIPHASH methods.
  - `recursionavailable` (compat: `recursion_available`) applies to DNS
    vservers.

  NITRO's GET of one vserver leaves these attributes out where they don't
  apply. Its listing, as seen on 14.1, reports them on every vserver that
  follows the first one they apply to. Declared on a vserver they don't
  apply to, such an attribute shows a change on every run without prefetch.
  With prefetch, it depends on where the vserver falls in the listing. The
  same listing feeds `puppet device --resource nitro_lbvserver` (and
  `netscaler_lbvserver`), so a manifest built from its output can carry
  these attributes where they don't apply: remove them there.
* **`cache_type => 'SERVER'`**: NITRO reports this cache type for ordinary
  services and servicegroups but refuses it on a create. As
  puppetlabs-netscaler did, `netscaler_service` and `netscaler_servicegroup`
  accept it and leave it out of the request, so their `puppet device
  --resource` output can be applied as is. `nitro_service` and
  `nitro_servicegroup` only know the documented cache types and leave
  `SERVER` out of what they read.
* **Saving**: the running configuration is saved only by an `nsconfig_save`
  resource, declared once in the device's catalog
  (`nsconfig_save { 'running': }`). It subscribes to every `nitro_*` and
  `netscaler_*` resource: Puppet saves at the end of the device's run when
  one of them changed, and skips the save when one of them failed, so the
  saved configuration stays the last one applied without errors. The changes
  that did go through stay in the running configuration only, until a later
  run changes something and saves (a run without changes does not save).
  Nothing is saved in noop mode, or when `--tags` leave the resource out. A
  failed save fails the resource, in the report and the exit code. Don't
  order it against those resources with `->`, `require`, `before`, or a
  `notify`/`subscribe` going from it to them: it would replace the
  subscription, so the run refuses it (`~>` towards it is fine). The run
  also refuses a second `nsconfig_save`.

### Purging

`resources { 'nitro_server': purge => true }` deletes the objects of a type
that the catalog does not declare. Before using it, know that:

* **Purge one family per NITRO type.** `nitro_server` and `netscaler_server`
  read the same objects, but Puppet tells resources apart by type: purging
  `nitro_server` deletes a server declared as `netscaler_server`, and the
  same run creates it again. Pick one family for a type, declare all its
  objects with it, and purge only that family.
* **Built-in objects are listed too.** A type-wide purge also targets what the
  appliance ships with: the built-in monitors (`ping`, `tcp`, `http`,
  `ping-default`, ...) and the system certificates (`ns-server-certificate`,
  `ns-sftrust-certificate`). NITRO refuses to delete them, so each one fails
  on every run, as with puppetlabs-netscaler. Declare them, or don't purge
  `lbmonitor` and `sslcertkey`.
* **NetScaler CPX** creates its `cpx_default_dns_*` vservers, service groups
  and monitor bindings itself. They are ordinary objects: a purge deletes
  them, which breaks the CPX's DNS resolution until it restarts.
* **Children deleted with their parent**: NITRO deletes the services of a
  server, the members of a service group and the bindings of a vserver
  together with it. A purged child that is already gone counts as deleted.
* **`nitro_sslvserver`** has no `ensure` and cannot be purged: Puppet
  fails the whole run ("Purging is only supported on types that accept
  'ensure'").

### Available types

| NITRO-native | puppetlabs-netscaler compatible |
|---|---|
| `nitro_server` | `netscaler_server` |
| `nitro_service` | `netscaler_service` |
| `nitro_servicegroup` | `netscaler_servicegroup` |
| `nitro_servicegroup_servicegroupmember_binding` | `netscaler_servicegroup_member` |
| `nitro_lbvserver` | `netscaler_lbvserver` |
| `nitro_lbvserver_service_binding` | `netscaler_lbvserver_service_binding` |
| `nitro_lbvserver_servicegroup_binding` | `netscaler_lbvserver_servicegroup_binding` |
| `nitro_lbmonitor` | `netscaler_lbmonitor` |
| `nitro_service_lbmonitor_binding` | `netscaler_service_lbmonitor_binding` |
| `nitro_servicegroup_lbmonitor_binding` | `netscaler_servicegroup_lbmonitor_binding` |
| `nitro_csvserver` | `netscaler_csvserver` |
| `nitro_csvserver_lbvserver_binding` | (`netscaler_csvserver` `default_lbvserver`) |
| `nitro_cspolicy` | `netscaler_cspolicy` |
| `nitro_csaction` | `netscaler_csaction` |
| `nitro_csvserver_cspolicy_binding` | `netscaler_csvserver_cspolicy_binding` |
| `nitro_sslcertkey` | `netscaler_sslcertkey` |
| `nitro_sslvserver` | |
| `nitro_sslvserver_sslcertkey_binding` | `netscaler_sslvserver` (it was a binding) |
| `nitro_sslvserver_sslciphersuite_binding` | |

## Migrating from puppetlabs-netscaler

1. Replace puppetlabs-netscaler with this module (in your `Puppetfile`, for
   example). Both are called `netscaler`, so only one can be installed.
2. Keep the existing `device.conf`. The legacy URL form is still accepted, but
   the appliance's certificate is now verified (see "Known differences"
   below). If the appliance uses a self-signed certificate, append
   `?ssl_verify=false` to the URL, or better, switch to a HOCON config with
   `ca_file`.
3. Keep `include netscaler` on the proxy agent if you have it. The class still
   exists but does nothing, because the faraday gems are no longer needed. You
   can uninstall them.
4. Existing `netscaler_*` resources keep working. The old value spellings
   (`true`, `yes`, `on`, `ENABLED`, ...) and numeric strings (`port => '80'`)
   are accepted.
5. Port manifests to the `nitro_*` types whenever convenient.

Known differences:

* Attributes that no longer exist in NITRO 14.1 are accepted but ignored, with
  a warning: `sure_connect`, `priority_queuing` and `http_compression`, the
  classic `cspolicy` `domain`/`url` (use `expression`), and `purge_bindings`.
* The 31 other puppetlabs-netscaler types (`netscaler_nsip`,
  `netscaler_rewritepolicy`, `netscaler_responderpolicy`, `netscaler_vlan`,
  `netscaler_route`, `netscaler_user`, `netscaler_file`, ...) have no
  compatibility type yet.
* The configuration can be saved, with an `nsconfig_save` resource. Without
  it, nothing is saved, as with the old module.
* The TLS certificate of the appliance is verified by default (`ssl_verify`),
  for the legacy URL form too. This is a deliberate change: puppetlabs-netscaler
  never verified it, so anyone able to intercept the connection could read the
  credentials. To get the old behaviour back, disable verification explicitly,
  either in the legacy URL
  (`url https://nsroot:secret@ns01.example.com/nitro/v1/?ssl_verify=false`) or
  with `ssl_verify: false` in the HOCON config. The safer option is to keep
  verification on and point `ca_file` at the CA that signed the appliance's
  certificate (or at the self-signed certificate itself). `ca_file` is only
  available in the HOCON config, not as a legacy URL parameter.

## Adding NITRO resources

The `nitro_*` types are generated. To support another NITRO resource:

1. Extract the NITRO OpenAPI tarball (`nitro-oas.tgz`) and add the resource to
   [tools/resources.yaml](tools/resources.yaml). Bindings need `namevars`.
   Look at the file header for the other knobs (`write_only`, `sensitive`,
   `action_updates`, `init_only`, `kind: settings`, ...).
2. Regenerate the types (see below for the two input directories).

3. Run the tests. `spec/unit/puppet/type/types_spec.rb` covers every generated
   type automatically.

The generator also reads the NITRO REST reference (`nitro-rest.tgz`) to find
the attributes a GET never returns (for example `service` `ip`). Those become
parameters, so they are sent but never compared. Pass both directories:

```console
rake generate OAS=/path/to/nitro-oas/config REST=/path/to/nitro-rest/html/config
```

When a new NetScaler release (and new NITRO tarballs) comes out, compare it
with what is committed before regenerating:

```console
rake generate:diff OAS=/path/to/nitro-oas/config REST=/path/to/nitro-rest/html/config
```

It writes nothing. It prints the NITRO release change and, per resource,
attributes added or removed and changes of data type (ranges, allowed values),
of create/update behaviour and of keys, and exits with 1 when something
differs. `lib/puppet_x/netscaler/specs.rb` records the release the committed
definitions come from (`NITRO_VERSION`).

The test fixtures under `spec/fixtures/` are hand-written: they only mimic the
structure of the NITRO files, so no NITRO documentation is copied into the
repository.

Don't edit the generated files (`lib/puppet/type/nitro_*.rb`,
`lib/puppet/provider/nitro_*`, `lib/puppet_x/netscaler/specs.rb`) by hand.
The compatibility types are generated from
`lib/puppet_x/netscaler/compat_definitions.rb` with `rake generate:compat`.
After that, regenerate `REFERENCE.md` with `rake strings:generate:reference`.

## Credits and provenance

* The `netscaler_*` compatibility types are derived from
  [puppetlabs-netscaler](https://github.com/puppetlabs/puppetlabs-netscaler)
  (Copyright 2014 Puppet, Inc., Apache-2.0): type and attribute names,
  attribute mappings onto NITRO, value spellings and autorequires.
* The `nitro_*` types are generated by `tools/generate.rb` from the NetScaler
  NITRO API definitions of NetScaler 14.1 build 73.58: the OpenAPI
  specification (`nitro-oas.tgz`) and the REST API reference
  (`nitro-rest.tgz`), downloaded directly from a NetScaler VPX appliance. The
  release is recorded as `NITRO_VERSION` in `lib/puppet_x/netscaler/specs.rb`
  and in the header of every generated file. The archives themselves are not
  part of this module.

This section covers the same attributions as the
[NOTICE](https://github.com/bigon/puppet-netscaler/blob/main/NOTICE) file
of the repository, which the module package does not include.

## Development

Tests and checks run in the Vox Pupuli voxbox container (its entrypoint is
`rake`, so several tasks can be passed at once):

```console
podman run --rm -v $PWD:/repo:Z -w /repo ghcr.io/voxpupuli/voxbox:10.1.1-openvox8 syntax spec lint rubocop metadata_lint check
podman run --rm -v $PWD:/repo:Z -w /repo -e SPEC=spec/unit/puppet_x/netscaler/nitro_resource_spec.rb ghcr.io/voxpupuli/voxbox:10.1.1-openvox8 spec
podman run --rm -v $PWD:/repo:Z -w /repo ghcr.io/voxpupuli/voxbox:10.1.1-openvox8 rubocop:autocorrect
```

After a change to the documentation of a type or class, regenerate
`REFERENCE.md` (CI checks it is up to date):

```console
podman run --rm -v $PWD:/repo:Z -w /repo ghcr.io/voxpupuli/voxbox:10.1.1-openvox8 strings:generate:reference
```

With Bundler, `PUPPET_RESOURCE_API_VERSION` selects the Resource API release
(1.8.16 is taken from its git tag, it was never published on rubygems.org) and
`OPENVOX_GEM_VERSION` the openvox gem. The openvox gems 8.24 to 8.33 accept
only 1.9.2 or later, so test older releases with openvox 8.23.1, as CI does:

```console
OPENVOX_GEM_VERSION=8.23.1 PUPPET_RESOURCE_API_VERSION=1.8.16 bundle exec rake spec
```

### Acceptance tests

`spec/acceptance` runs the real `puppet device` against a real NITRO API and
checks the result with plain NITRO calls: the load balancer of
`examples/loadbalancer.pp` (`nitro_*` types) and the puppetlabs-netscaler
manifest of `examples/legacy.pp` (`netscaler_*` types, legacy device.conf URL),
each with and without prefetch, then `nsconfig_save` and the device facts.
Every run must change what it should, then a second run must change nothing.

Both tasks below run the tests in VoxBox, as the calling user, from the host
(`VOXBOX` selects the image). Against a local
[NetScaler CPX](https://quay.io/repository/netscaler/netscaler-cpx) container
(`CPX` selects its name, default `netscaler-cpx-test`), VoxBox joins the CPX's
podman network and uses NITRO over HTTPS on 9443. The CPX certificate is valid
for no address, so certificates are not verified there. The nsroot password is
read from the CPX unless `NETSCALER_PASSWORD` is set:

```console
rake acceptance:cpx
SPEC=spec/acceptance/facts_spec.rb rake acceptance:cpx
```

Against any other appliance (use a lab appliance only), set the endpoint in the
environment (`VOXBOX_NETWORK` picks VoxBox's podman network if needed):

```console
export NETSCALER_HOST=vpx.example.com NETSCALER_PASSWORD=... NETSCALER_CA_FILE=/path/to/ca.pem
rake acceptance:remote
```

With a bundle on the host, `rake acceptance` (or `rspec spec/acceptance`)
runs them directly; `PUPPET_BIN` overrides how `puppet` is started (default:
the `puppet` executable of the openvox or puppet gem). Without `NETSCALER_HOST`
and `NETSCALER_PASSWORD` every acceptance example is skipped (the rake tasks
fail instead); the unit specs are not affected when they run in the same
process.

Certificates are verified by name: `NETSCALER_HOST` must match the
appliance certificate (its subject alternative names), not only be signed by
`NETSCALER_CA_FILE`.

| Variable | Default |
|---|---|
| `NETSCALER_HOST`, `NETSCALER_PASSWORD` | required |
| `NETSCALER_USER` | `nsroot` |
| `NETSCALER_SSL`, `NETSCALER_SSL_VERIFY` | `true` |
| `NETSCALER_PORT` | 443, or 80 without SSL |
| `NETSCALER_CA_FILE` | none (with the legacy URL, which has no `ca_file` option, the tests pass it as `SSL_CERT_FILE`); `acceptance:remote` copies it into `.acceptance/` for the run |
| `NETSCALER_ALLOW_SAVE` | `no`: the `nsconfig_save` test saves the appliance configuration, all of it: including changes other people have not saved yet (`rake acceptance:cpx` sets it to `yes`) |
| `NETSCALER_KEEP` | `no`: `yes` keeps each example's `puppet device` directory (device.conf, credentials, run reports) for debugging, under `.acceptance/` with the rake tasks |
| `NETSCALER_BREAK_LOCK` | `no`: `yes` takes the appliance over from a run that is gone (see below) |
| `NETSCALER_READ_ONLY` | `no`: `yes` for a production appliance: only the read-only examples (the facts) run, without lock or sweep, and `puppet device` and the tests refuse any HTTP request but GET |

Boolean variables are false when `false`, `no` or `0`, true for any other
value, and take their default when empty or unset.

The tests only create objects named `puppetacc_*`, with addresses in
198.51.100.0/24 (TEST-NET-2). Before each example and at the end they delete
leftovers: objects whose name starts with `puppetacc_` (in any case, NITRO
names are case-insensitive) and, for servers, services and vservers, whose
address is in that subnet. Servicegroups and monitors have no address: the
tests leave those bound to other objects alone, with a warning. Only one run at a time can use an appliance, as
runs would delete each other's objects: a run creates the server
`puppetacc_lock` (198.51.100.254, its comment names the run) and removes it at
the end; another run fails while it exists. After a run was killed, delete
that server or set `NETSCALER_BREAK_LOCK=yes`.

`puppet device --apply` ignores `--detailed-exitcodes` and exits 0 even when
resources fail, so the tests read the run status from the device's
`last_run_report.yaml`.

The load balancer examples remove everything in one run, which needs the
removal order described under Ordering (NITRO refuses to delete a monitor that
is still bound, errorcode 2131, or an lbvserver a csvserver still uses, 1409).

## Limitations

* The unit and integration tests mock all HTTP traffic. The acceptance tests
  (see Development) talk to a real appliance but only run locally, not in CI.
* Requires Puppet or OpenVox 8 or newer. The unit tests run against the
  Puppet Resource API releases the agent packages ship: 1.8.16 (puppet-agent
  8.0 and 8.1), 1.9.0 (puppet-agent 8.2 to 8.10, openvox-agent 8 before
  8.28.1), 1.9.2 (openvox-agent 8.28.1 and later, Debian's
  ruby-puppet-resource-api) and 2.0.1 (openvox-agent 9), plus 2.1.0.
* NITRO sessions use the per-request `X-NITRO-USER`/`X-NITRO-PASS`
  authentication; no session token is cached.
* Partitions (`/nitro/v1/config` in the admin partition only) and cluster/HA
  specific endpoints are not handled.

## License

Copyright 2026 Laurent Bigonville

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.

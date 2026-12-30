# AWS Network Configuration

Create production-ready AWS VPCs with IPAM-backed CIDR allocation, dual-stack IPv6 support, and flexible NAT strategies. Designed to grow from individual projects to enterprise deployments.

## Quick Start

### Minimal Network (Manual CIDRs)

The simplest configuration with explicit CIDR blocks:

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: my-network
  namespace: dev
spec:
  region: us-east-1
  providerConfigRef:
    name: default
  vpc:
    cidr: "10.1.0.0/16"
  subnets:
    - name: my-network-public-a
      cidr: "10.1.0.0/24"
      availabilityZone: a
      public: true
    - name: my-network-public-b
      cidr: "10.1.1.0/24"
      availabilityZone: b
      public: true
    - name: my-network-private-a
      cidr: "10.1.16.0/20"
      availabilityZone: a
    - name: my-network-private-b
      cidr: "10.1.32.0/20"
      availabilityZone: b
```

**Cost: ~$0/mo** | **Created: VPC, 4 subnets, IGW, route tables**

### IPAM + Dual-Stack (Recommended)

For enterprise deployments, use IPAM for automatic CIDR allocation:

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: my-network
  namespace: dev
spec:
  region: us-east-1
  providerConfigRef:
    name: default
  ipam:
    ipv4:
      enabled: true
      poolId: ipam-pool-0123456789abcdef0
      netmaskLength: 16
    ipv6Gua:
      enabled: true
      poolId: ipam-pool-0fedcba9876543210
      netmaskLength: 56
    resourcePlanning:
      # The IPAM administrator creates pools sourced from this workload VPC.
      providerConfigRef:
        name: network
      ipv4:
        enabled: true
        scopeId: ipam-scope-private0123456789
        # externalName: ipam-pool-existing-ipv4-planning
      ipv6:
        enabled: true
        scopeId: ipam-scope-public0123456789
        # externalName: ipam-pool-existing-ipv6-planning
  subnetLayout:
    ipv6NetmaskLength: 64
    availabilityZones: [a, b, c]
    public:
      enabled: true
      netmaskLength: 24
    private:
      enabled: true
      netmaskLength: 20
  nat:
    enabled: false
```

**Cost: ~$0/mo** | **Created: VPC, 6 subnets, IGW, Egress-Only IGW, routes**

### Why No NAT by Default?

For Kubernetes workloads, NAT Gateways are often unnecessary:

1. **Public ingress via Load Balancers** - The platform handles external traffic to your services
2. **IPv6 egress is free** - Pods use the Egress-Only Internet Gateway for outbound IPv6 traffic
3. **VPC Endpoints for AWS services** - Access ECR, S3 via private endpoints

This saves ~$32/mo. Add NAT later if you need IPv4 egress to external services.

## Why Start with IPAM + IPv6?

### IPAM Benefits
- **No CIDR planning** - Automatic allocation from centrally managed pools
- **No conflicts** - IPAM prevents overlapping ranges across VPCs
- **Multi-account ready** - Share pools via RAM when you scale

For Amazon-provided IPv6 GUA, use a Regional IPAM pool (for example `/52`) to
allocate a `/56` to each VPC. Subnets then allocate `/64`s from a VPC
resource-planning pool whose source resource is that VPC.

When the planning pools and workload VPC are in different AWS accounts, share
the planning pools with the workload account or its OU through AWS RAM. The
Foundation `ramShares` API can manage this after the Network status exposes the
planning pool IDs.

### IPv6 Benefits
- **EKS Auto Mode** - IPv6 prevents IP exhaustion when scaling
- **Future-proof** - Native dual-stack from day one
- **Cost savings** - Egress-Only IGW is free (vs $32/mo NAT per AZ for IPv4)

## Understanding NAT Gateways

### What is NAT and Why Do You Need It?

**NAT (Network Address Translation)** allows resources in private subnets to initiate outbound connections to the internet while remaining unreachable from the internet.

**Common use cases requiring outbound internet access:**
- Pulling container images from Docker Hub or external registries
- Calling external APIs (payment processors, SaaS services)
- Downloading OS updates and security patches
- Sending logs/metrics to external platforms

### NAT Gateway Costs

| Component | Cost |
|-----------|------|
| NAT Gateway (per hour) | ~$0.045/hr (~$32/mo) |
| Data processing | $0.045/GB |

**This is per NAT Gateway.** With HighlyAvailable (one per AZ), you're paying 3x the base cost.

### NAT Strategies Explained

| Strategy | NAT Gateways | Monthly Cost | Use Case |
|----------|--------------|--------------|----------|
| **None** | 0 | $0 | Isolated workloads, no internet needed |
| **SingleAz** | 1, plus explicitly requested extras | ~$32 per gateway | Dev/test, cost-sensitive |
| **HighlyAvailable** | 1 per AZ (3) | ~$96 | Production, uptime-critical |

### Select a SingleAz gateway and stage a cutover

`nat.singleAzSuffix` selects the public AZ used by every private IPv4 default
route with `SingleAz`. Omit it to keep the first alphabetically sorted configured
AZ. Changing the order of `subnetLayout.availabilityZones` does not change that
fallback. A requested suffix must have a public subnet; an invalid request fails
the composition before applying a partial desired set. The controls below apply
only when NAT is enabled with `SingleAz`.

`nat.additionalAzSuffixes` creates or retains extra gateways without changing
route targets. When the currently referenced gateway is retained in this set,
existing Route references stay on it until the selected replacement is Ready.
Private IPv4 routes use `natGatewayIdRef.policy.resolve: Always` so cached NAT
IDs follow changed references, including when returning to default placement or
changing strategy. The default AZ selection and existing route targets stay the same.
The Route always remains desired; a later readiness dip preserves its current
reference instead of switching traffic back. Keep the existing subnet layout and move from `a` to `c` in three
separately verified steps:

1. **Prepare:** keep routes on `a` and create `c` alongside it.

   ```yaml
   nat:
     enabled: true
     strategy: SingleAz
     singleAzSuffix: a
     additionalAzSuffixes: [c]
   ```

   Wait for NAT-c to be available in its expected public subnet. Check the
   existing routes still use NAT-a; do not treat an allocated NAT ID as availability.
2. **Cut over:** select `c` and retain `a` for recovery.

   ```yaml
   nat:
     enabled: true
     strategy: SingleAz
     singleAzSuffix: c
     additionalAzSuffixes: [a]
   ```

   Check every private IPv4 default route targets NAT-c and verify outbound
   connectivity from workloads. The new gateway uses a new public IP; update
   any source-IP allowlists before cutover and allow for outbound reconnections.
   Retaining NAT-a does not transfer existing connection state.
3. **Retire:** after route and egress verification, remove `additionalAzSuffixes`.
   Subnet names/CIDRs and private Route names stay stable through these steps.
   With Delete permitted, the obsolete gateway/EIP are removed; with management
   policies excluding Delete, AWS retains them. In that case, explicitly review
   and remove the now-unused AWS NAT/EIP to stop their ongoing charges. Verify
   no route still points to the old gateway before deleting it.

Routes include the observed IDs of their selected NAT gateway and route table
alongside their references once those resources exist. This keeps both IDs under
composition ownership when the provider re-resolves a changed reference. IDs
remain present across readiness changes; initial creation still uses references
until the target IDs are available.

See [the selected-AZ example](examples/networks/single-az-nat.yaml). The active
suffix can also appear in the additional list without creating a duplicate gateway.
`HighlyAvailable` continues to create one gateway per public AZ and route each
private AZ to its local gateway. `None` and disabled NAT continue to create none.

### IPv6 Changes Everything

With dual-stack networking, IPv6 traffic uses an **Egress-Only Internet Gateway** instead of NAT:

| Feature | NAT Gateway (IPv4) | Egress-Only IGW (IPv6) |
|---------|-------------------|------------------------|
| Hourly cost | ~$0.045/hr | **Free** |
| Data processing | $0.045/GB | **Free** |
| HA requirement | 1 per AZ | 1 total (regional) |

## Use Cases

### Stage 1: Individual Developer (~$0/mo)

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: dev-vpc
spec:
  region: us-east-1
  providerConfigRef:
    name: default
  vpc:
    cidr: "10.1.0.0/16"
  subnets:
    - name: dev-public-a
      cidr: "10.1.0.0/24"
      availabilityZone: a
      public: true
    - name: dev-public-b
      cidr: "10.1.1.0/24"
      availabilityZone: b
      public: true
    - name: dev-private-a
      cidr: "10.1.16.0/20"
      availabilityZone: a
    - name: dev-private-b
      cidr: "10.1.32.0/20"
      availabilityZone: b
```

### Stage 2: Small Team with NAT (~$32/mo)

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: team-vpc
spec:
  region: us-west-2
  providerConfigRef:
    name: default
  tags:
    team: platform
    environment: production
  vpc:
    cidr: "10.2.0.0/16"
  subnets:
    - name: team-public-a
      cidr: "10.2.0.0/24"
      availabilityZone: a
      public: true
    - name: team-public-b
      cidr: "10.2.1.0/24"
      availabilityZone: b
      public: true
    - name: team-public-c
      cidr: "10.2.2.0/24"
      availabilityZone: c
      public: true
    - name: team-private-a
      cidr: "10.2.16.0/20"
      availabilityZone: a
    - name: team-private-b
      cidr: "10.2.32.0/20"
      availabilityZone: b
    - name: team-private-c
      cidr: "10.2.48.0/20"
      availabilityZone: c
  nat:
    enabled: true
    strategy: SingleAz
```

### Stage 3: Production with HA NAT (~$96/mo)

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: prod-vpc
spec:
  region: us-east-1
  providerConfigRef:
    name: aws-prod
  tags:
    environment: production
    cost-center: engineering
  vpc:
    cidr: "10.5.0.0/16"
  subnets:
    - name: ha-public-a
      cidr: "10.5.0.0/24"
      availabilityZone: a
      public: true
    - name: ha-public-b
      cidr: "10.5.1.0/24"
      availabilityZone: b
      public: true
    - name: ha-public-c
      cidr: "10.5.2.0/24"
      availabilityZone: c
      public: true
    - name: ha-private-a
      cidr: "10.5.16.0/20"
      availabilityZone: a
    - name: ha-private-b
      cidr: "10.5.32.0/20"
      availabilityZone: b
    - name: ha-private-c
      cidr: "10.5.48.0/20"
      availabilityZone: c
  nat:
    enabled: true
    strategy: HighlyAvailable
```

### Stage 4: Dual-Stack with ULA IPv6

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: dual-stack
spec:
  region: us-east-1
  providerConfigRef:
    name: default
  vpc:
    cidr: "10.3.0.0/16"
    ipv6:
      ula:
        enabled: true
        cidr: "fd00:dead:beef::/56"
        ipamPoolId: ipam-pool-0abc123
  subnets:
    - name: ds-public-a
      cidr: "10.3.0.0/24"
      availabilityZone: a
      public: true
      ipv6:
        ulaCidr: "fd00:dead:beef::/64"
    - name: ds-public-b
      cidr: "10.3.1.0/24"
      availabilityZone: b
      public: true
      ipv6:
        ulaCidr: "fd00:dead:beef:1::/64"
    - name: ds-private-a
      cidr: "10.3.16.0/20"
      availabilityZone: a
      ipv6:
        ulaCidr: "fd00:dead:beef:100::/64"
    - name: ds-private-b
      cidr: "10.3.32.0/20"
      availabilityZone: b
      ipv6:
        ulaCidr: "fd00:dead:beef:101::/64"
  nat:
    enabled: true
    strategy: SingleAz
```

### Stage 5: Dual-Stack with Amazon-Provided IPv6

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: dual-stack-amazon
spec:
  region: us-east-1
  providerConfigRef:
    name: default
  vpc:
    cidr: "10.4.0.0/16"
    ipv6:
      amazonProvided:
        enabled: true
  subnets:
    - name: dsa-public-a
      cidr: "10.4.0.0/24"
      availabilityZone: a
      public: true
    - name: dsa-public-b
      cidr: "10.4.1.0/24"
      availabilityZone: b
      public: true
    - name: dsa-private-a
      cidr: "10.4.16.0/20"
      availabilityZone: a
    - name: dsa-private-b
      cidr: "10.4.32.0/20"
      availabilityZone: b
  nat:
    enabled: true
    strategy: SingleAz
```

### Stage 6: Enterprise with IPAM + TGW + Flow Logs

```yaml
apiVersion: aws.hops.ops.com.ai/v1alpha1
kind: Network
metadata:
  name: enterprise-vpc
  namespace: acme-prod
spec:
  region: us-east-1
  providerConfigRef:
    name: acme-aws-prod
  tags:
    environment: production
    compliance: soc2
    cost-center: "12345"
  ipam:
    ipv4:
      enabled: true
      poolId: ipam-pool-enterprise123
      netmaskLength: 16
    ipv6Ula:
      enabled: true
      poolId: ipam-pool-ipv6-enterprise
      netmaskLength: 56
  subnetLayout:
    availabilityZones: [a, b, c]
    public:
      enabled: true
      netmaskLength: 24
    private:
      enabled: true
      netmaskLength: 18
  nat:
    enabled: true
    strategy: HighlyAvailable
  transitGateway:
    enabled: true
    config:
      tgwId: tgw-abc123
      routeTablePropagation: true
  flowLogs:
    enabled: true
    config:
      destination: s3
      logDestinationArn: arn:aws:s3:::acme-vpc-flow-logs
      trafficType: ALL
```

### Importing an Existing VPC

List what exists and let Crossplane observe it. `examples/networks/import-observe-only.yaml`
imports a VPC with a public subnet in one zone and private subnets in two:

```yaml
spec:
  managementPolicies: ["Observe"]
  vpc:
    cidr: "10.20.0.0/16"
    externalName: vpc-0123456789abcdef0
    ipv6:
      amazonProvided:
        enabled: true
  subnets:
    - name: prod-public-a
      externalName: subnet-0111111111111111a
      cidr: "10.20.0.0/24"
      availabilityZone: a
      public: true
      ipv6:
        amazonProvidedCidr: "2600:1f16:abc::/64"
        assignAddressOnCreation: false
      forProvider:
        mapPublicIpOnLaunch: false
        tags:
          Name: legacy-public-a
          crossplane-name: legacy-public-a
  routeTables:
    externalNames:
      public: rtb-0aaaaaaaaaaaaaaa0
    associationExternalNames:
      prod-public-a: rtbassoc-0aaaa11111111111a
    forProvider:
      public:
        tags: {}
  flowLogs:
    enabled: true
    externalName: fl-0123456789abcdef0
    config:
      destination: s3
      logDestinationArn: arn:aws:s3:::prod-vpc-flow-logs
```

- Write values as AWS reports them. The provider compares an IPv6 CIDR as a
  plain string: `2600:1f16:abc::/64`, not `2600:1f16:abc:0::/64`.
- A listed subnet without `ipv6` renders no IPv6 fields. State the /64 of every
  subnet that has one: when the provider updates a subnet whose spec names no
  IPv6 block, it removes the block.
- An IPv6-only subnet (AWS reports `Ipv6Native: true` and no `CidrBlock`) goes in
  `subnets[]` like any other:
  - It has `ipv6.native: true` and its /64, and no `cidr`.
  - Like for every subnet, `ipv6.assignAddressOnCreation: false` when AWS
    reports that. What AWS reports as true of `enableDns64` and
    `enableResourceNameDnsAaaaRecordOnLaunch`, and a
    `privateDnsHostnameTypeOnLaunch` of `resource-name`, go in `forProvider`.
  - A table that only IPv6-only subnets use has the default route `::/0` and no
    `0.0.0.0/0`. If AWS has one, state it in `routeTables.routes`. So too a NAT64
    route: `64:ff9b::/96` with the NAT gateway's ID as `target`.

  See `examples/networks/import-ipv6-only-subnets.yaml`.
- `routeTables.associationExternalNames` is keyed by subnet name, falling back
  to `{tier}-{az}`.
- `forProvider` is a pass-through to the managed resource. Each key is rendered
  after the Network's own fields and replaces that field whole. Without
  `forProvider.tags` a resource gets the stamped tags (`Name`,
  `hops.ops.com.ai/*`, `kubernetes.io/role/*` on subnets, `spec.tags`); with
  it, `forProvider.tags` is the complete tag set of that one resource (`{}` for
  none). Live tags differ per resource, so each one has its own:

  | Resource | External name | `forProvider` |
  |----------|---------------|---------------|
  | VPC | `vpc.externalName` | `vpc.forProvider` |
  | Secondary IPv4 range | `vpc.secondaryCidrs[].externalName` | none (untagged) |
  | Listed subnet | `subnets[].externalName` | `subnets[].forProvider` |
  | Layout subnet | `subnetLayout.externalNames.{tier}-{az}` | `subnetLayout.forProvider.{tier}-{az}` |
  | Internet gateway | `internetGateway.externalName` | `internetGateway.forProvider` |
  | Egress-only gateway | `egressOnlyInternetGateway.externalName` | `egressOnlyInternetGateway.forProvider` |
  | Route table | `routeTables.externalNames.{public\|private-{az}\|{tier}-{key}}` | `routeTables.forProvider.{same key}` |
  | NAT gateway | `nat.externalNames.{az}` | `nat.forProvider.{az}` |
  | Elastic IP | `nat.eipExternalNames.{az}` | `nat.eipForProvider.{az}` |
  | Transit gateway attachment | `transitGateway.externalName` | `transitGateway.forProvider` |
  | VPC endpoint | `vpcEndpoints[].externalName` | `vpcEndpoints[].forProvider` |
  | VPC endpoint association | derived from the endpoint's and the route table's, subnet's or security group's | none (untagged) |
  | Flow log | `flowLogs.externalName`, `additionalFlowLogs[].externalName` | `flowLogs.forProvider`, `additionalFlowLogs[].forProvider` |
  | Planning pool | `ipam.resourcePlanning.{ipv4\|ipv6}.externalName` | `ipam.resourcePlanning.{ipv4\|ipv6}.forProvider` |
  | Planning pool CIDR | `ipam.resourcePlanning.{ipv4\|ipv6}.cidrExternalName` | none |
  | Route | `routeTables.routes.{table key}[].externalName` (`{route table ID}_{destination}`, optional) | `routeTables.routes.{table key}[].forProvider` |
  | Route table association | `routeTables.associationExternalNames.{subnet name}` | none (untagged) |

- `vpc.secondaryCidrs` lists the VPC's IPv4 ranges next to `vpc.cidr`, each with
  its association ID. State the `cidr` of an imported range even when IPAM
  allocated it, and leave `ipamPoolId` out: AWS does not report the pool. See
  `examples/networks/import-secondary-cidrs.yaml`.
- `mapPublicIpOnLaunch` follows the tier. A public subnet with it off, or a
  private one with it on, states it in its `forProvider`.
- AWS assigns the ids of a transit gateway attachment and a flow log, so an
  import states `transitGateway.externalName` and `flowLogs.externalName`.
  The attachment lists every private subnet that is not IPv6-only, unless
  `transitGateway.forProvider.subnetIdRefs` names the ones it is in.
- `vpcEndpoints` lists the VPC's endpoints. Their associations are found by the
  external names of the endpoint and of the route tables and subnets it names,
  so give all of them one. An endpoint that an AWS service manages (AWS reports
  `RequesterManaged`) is that service's, not the Network's. List every security
  group an endpoint has, the VPC's default one too if it is there. See
  `examples/networks/import-vpc-endpoints.yaml`.
- A VPC with more than one flow log states the first in `flowLogs` and the rest
  in `additionalFlowLogs`. A flow log with an aggregation interval of 60 seconds
  states `forProvider.maxAggregationInterval`: the provider's default is 600, and
  every field of a flow log but its tags is fixed at creation. See
  `examples/networks/import-flow-logs.yaml`.
- A Network renders the default routes (public to the internet gateway, private
  to the NAT and egress-only gateways). State every other static route in
  `routeTables.routes.{table key}`; a stated `0.0.0.0/0` or `::/0` replaces that
  table's default route, and `routeTables.defaultRoutes.{table key}: false` says
  that a table has none. Leave out what AWS maintains: local routes, propagated
  routes and the prefix list routes of gateway endpoints. See
  `examples/networks/import-routes.yaml`.
- `subnets[].routeTable` names the route table a subnet uses. Omitted, public
  subnets share one table (`public`) and private subnets one per zone
  (`private-{az}`). Give private subnets of several zones one key when they
  share a table, and two subnets of one zone different keys when they do not;
  `examples/networks/import-route-table-keys.yaml` does both. A table is keyed
  `{tier}-{key}` in `routeTables.externalNames` and `routeTables.forProvider`.
- A route table that no subnet uses goes in `routeTables.additionalKeys`, with
  its ID in `routeTables.externalNames` and its tags in `routeTables.forProvider`
  under the same key:
  - The key is `{tier}-{key}`: `public` for a table with a route to an internet
    gateway, else `private`, then a key of its own. The ID without `rtb-` always
    is one. A zone's letter or a key that `subnets[].routeTable` states is not:
    it names the table those subnets use.
  - It has no default routes, so state every static route it has, `0.0.0.0/0`
    and `::/0` too, in `routeTables.routes`. `defaultRoutes` is not needed.
  - The VPC's main route table is stated the same way when no listed subnet
    relies on it. AWS deletes it only with its VPC, so before managing such a
    Network leave `Delete` out of `routeTables.managementPolicies`: the table's
    deletion would fail, and the VPC's waits for it.

  See `examples/networks/import-unused-route-tables.yaml`.

## Cost Summary

| Configuration | NAT Strategy | Monthly Cost |
|--------------|--------------|--------------|
| Minimal (no NAT) | None | $0 |
| With SingleAz NAT | SingleAz | ~$32 |
| Production (HA NAT) | HighlyAvailable | ~$96 |
| Enterprise (HA + TGW) | HighlyAvailable | ~$132+ |

**Note:** IPv6 egress via Egress-Only IGW is free. Only IPv4 NAT Gateways cost money.

## API Reference

### spec

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `region` | string | Yes | AWS region |
| `providerConfigRef.name` | string | No | AWS ProviderConfig name (default: "default") |
| `providerConfigRef.kind` | string | No | Provider config kind (default: "ProviderConfig") |
| `tags` | object | No | Additional AWS tags |
| `managementPolicies` | []string | No | Management policies (default: ["*"]) |

### spec.vpc

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `cidr` | string | No* | IPv4 CIDR block (e.g., "10.1.0.0/16") |
| `secondaryCidrs[]` | []object | No | IPv4 ranges next to `cidr`; see below |
| `ipv6.ula.enabled` | boolean | No | Enable ULA IPv6 |
| `ipv6.ula.cidr` | string | No | ULA IPv6 CIDR (e.g., "fd00::/56") |
| `ipv6.ula.ipamPoolId` | string | No | IPAM pool ID for ULA IPv6 |
| `ipv6.amazonProvided.enabled` | boolean | No | Request Amazon-provided /56 IPv6 |
| `externalName` | string | No | VPC ID to import |
| `forProvider` | object | No | Pass-through for VPC forProvider fields; each key replaces the rendered one (`tags` is the complete tag set) |

*Required unless using `ipam.ipv4`

### spec.vpc.secondaryCidrs[]

```yaml
spec:
  vpc:
    cidr: "10.0.0.0/16"
    secondaryCidrs:
      - name: pods
        cidr: "100.64.0.0/16"
      - name: burst
        ipamPoolId: ipam-pool-0123456789abcdef0
        netmaskLength: 20
```

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | Yes | Key of the range; the resource is `{network}-cidr-{name}` |
| `cidr` | string | No* | IPv4 CIDR block |
| `ipamPoolId` | string | No* | IPAM pool to allocate the range from; the result is in `status.network.cidr.ipv4Secondary` |
| `netmaskLength` | int | No | Size to allocate from the pool (default: the pool's) |
| `externalName` | string | No | CIDR association ID to import |

*One of the two is required

A new listed subnet in a secondary range is rendered once that range's
association ID is observed. `subnetLayout` uses the primary range only.

### spec.subnets[]

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | Yes | Subnet name |
| `cidr` | string | No* | IPv4 CIDR block |
| `availabilityZone` | string | Yes | AZ suffix (a, b, c) |
| `public` | boolean | No | Public subnet (default: false) |
| `routeTable` | string | No | Key of the route table the subnet uses (default: the shared table for public, the zone's for private) |
| `ipv6.ulaCidr` | string | No | ULA IPv6 /64 for subnet (used first when both are set) |
| `ipv6.amazonProvidedCidr` | string | No | Amazon IPv6 /64 for subnet |
| `ipv6.assignAddressOnCreation` | boolean | No | Assign IPv6 addresses to new interfaces; only used with a /64 (default: true) |
| `ipv6.native` | boolean | No | IPv6-only subnet: a /64 and no `cidr`; see below (default: false) |
| `externalName` | string | No | Subnet ID to import |
| `forProvider` | object | No | Pass-through for this subnet's forProvider fields, e.g. `mapPublicIpOnLaunch`, `tags` (the complete tag set) |

*Required unless using `ipam.ipv4` or `ipv6.native`

An IPv6-only subnet has a route table and an association like any other. AWS
fixes `ipv6.native` when it creates the subnet. What has no use without IPv4
passes over the subnet: it maps no public IPv4 address, holds no NAT gateway and
is not in the transit gateway attachment, and a route table that only IPv6-only
subnets use has the default route `::/0` but not `0.0.0.0/0`. To reach IPv4
addresses from it, set `enableDns64: true` in its `forProvider` and add a
`64:ff9b::/96` route to a NAT gateway in `routeTables.routes`. `subnetLayout`
makes no IPv6-only subnets.

### spec.ipam

| Field | Type | Description |
|-------|------|-------------|
| `ipv4.enabled` | boolean | Enable IPv4 CIDR allocation from IPAM |
| `ipv4.poolId` | string | IPAM pool ID |
| `ipv4.netmaskLength` | int | VPC netmask (default: 16) |
| `ipv6Ula.enabled` | boolean | Enable IPv6 ULA CIDR allocation from IPAM |
| `ipv6Ula.poolId` | string | IPAM pool ID for IPv6 |
| `ipv6Ula.netmaskLength` | int | VPC IPv6 netmask (default: 56) |
| `ipv6Gua.enabled` | boolean | Enable IPv6 GUA allocation from a regional IPAM pool |
| `ipv6Gua.poolId` | string | Regional Amazon-provided or BYOIP IPv6 IPAM pool ID |
| `ipv6Gua.netmaskLength` | int | VPC IPv6 netmask (default: 56) |
| `resourcePlanning.providerConfigRef` | object | ProviderConfig for the IPAM administrator account |
| `resourcePlanning.managementPolicies` | []string | Management operations for planning pools |
| `resourcePlanning.ipv4.enabled` | boolean | Create an IPv4 planning pool sourced from the VPC |
| `resourcePlanning.ipv4.externalName` | string | Existing IPv4 planning pool ID to import |
| `resourcePlanning.ipv4.scopeId` | string | Private IPAM scope containing the IPv4 regional pool |
| `resourcePlanning.ipv6.enabled` | boolean | Create an IPv6 planning pool sourced from the VPC |
| `resourcePlanning.ipv6.externalName` | string | Existing IPv6 planning pool ID to import |
| `resourcePlanning.{ipv4,ipv6}.cidrExternalName` | string | External name of the VPC CIDR provisioned to that pool (`<cidr>_<pool id>`) |
| `resourcePlanning.{ipv4,ipv6}.forProvider` | object | Pass-through for that planning pool (`tags` is the complete tag set) |
| `resourcePlanning.ipv6.publicIpSource` | string | IPv6 public address source (`amazon` or `byoip`) |
| `resourcePlanning.ipv6.scopeId` | string | IPAM scope containing the IPv6 regional pool |

### spec.subnetLayout

| Field | Type | Description |
|-------|------|-------------|
| `ipv4PoolId` | string | IPv4 VPC resource-planning IPAM pool ID |
| `ipv6PoolId` | string | IPv6 VPC resource-planning IPAM pool ID |
| `ipv6NetmaskLength` | int | IPv6 subnet netmask (default: 64) |
| `availabilityZones` | []string | AZs for subnet creation (default: [a, b, c]) |
| `public.enabled` | boolean | Create public subnets (default: true) |
| `public.netmaskLength` | int | Public subnet netmask (default: 24) |
| `private.enabled` | boolean | Create private subnets (default: true) |
| `private.netmaskLength` | int | Private subnet netmask (default: 20) |
| `externalNames` | object | Subnet IDs to import, keyed `{tier}-{az}` |
| `forProvider` | object | Pass-through per subnet, keyed `{tier}-{az}`, e.g. `mapPublicIpOnLaunch`, `tags` (the complete tag set) |

### spec.routeTables

A Network renders one public route table and one private table per zone, or the
tables that `subnets[].routeTable` names. Moving a live subnet to another table
re-associates it, so expect a short gap in that subnet's egress. A table no
subnet uses any more is deleted, unless `additionalKeys` lists it.

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `additionalKeys` | string[] | [] | Tables to have whether or not a subnet uses them, by key: `public` or `{tier}-{key}`; see below |
| `externalNames` | object | {} | Route table IDs to import, keyed `public`, `private-{az}` or `{tier}-{key}` |
| `associationExternalNames` | object | {} | Association IDs to import, keyed by subnet name or `{tier}-{az}` |
| `forProvider` | object | {} | Pass-through per route table, keyed like `externalNames` (`tags` is the complete tag set) |
| `routes` | object | {} | Routes per route table, keyed like `externalNames`; see below |
| `defaultRoutes` | object | {} | Whether a table has the Network's default routes, per route table key. Omitted: yes if a subnet uses the table (`0.0.0.0/0` only if one with a `cidr` does), no if only `additionalKeys` lists it |
| `managementPolicies` | []string | top-level | Management operations for route tables, associations and routes |

A route has a `destination` (IPv4 CIDR, IPv6 CIDR or `pl-` prefix list) and a
`target` (the ID or ARN; its form says which kind it is), plus `externalName`
and `forProvider`:

```yaml
spec:
  routeTables:
    routes:
      private-a:
        - destination: "10.0.0.0/8"
          target: tgw-0123456789abcdef0
        - destination: pl-0123456789abcdef0
          target: pcx-0123456789abcdef0
        # A target this cluster manages and whose ID is not known yet.
        - destination: "192.168.0.0/16"
          forProvider:
            networkInterfaceIdRef:
              name: my-appliance
    defaultRoutes:
      private-db: false
```

Replacing a default route of a live network deletes one route and creates
another to the same destination: that traffic is dropped in between, for up to
one provider poll interval.

`additionalKeys` lists route tables that need no subnet. Such a table has the
key it would have if a subnet named it, so every field keyed by route table, and
`vpcEndpoints[].routeTables`, takes it, and it stays the same resource when a
subnet starts or stops using it:

```yaml
spec:
  routeTables:
    additionalKeys: [private-spare]
    routes:
      private-spare:
        - destination: "10.0.0.0/8"
          target: tgw-0123456789abcdef0
```

It has only the routes `routes` states. `defaultRoutes.private-spare: true` adds
the default ones the Network has gateways for: a table no subnet uses has no
zone, so with `HighlyAvailable` NAT it gets no `0.0.0.0/0` unless its key is that
of a zone.

### spec.nat

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | boolean | false | Enable NAT Gateways |
| `strategy` | string | SingleAz | `SingleAz`, `HighlyAvailable`, `None` |
| `singleAzSuffix` | string | First sorted AZ | Active public AZ suffix for SingleAz private IPv4 routes |
| `additionalAzSuffixes` | string[] | [] | Extra SingleAz gateways to create/retain without retargeting routes |
| `externalNames` / `eipExternalNames` | object | {} | NAT gateway / allocation IDs to import, keyed by AZ suffix |
| `forProvider` / `eipForProvider` | object | {} | Pass-through per NAT gateway / elastic IP, keyed by AZ suffix (`tags` is the complete tag set) |

### spec.transitGateway

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | boolean | false | Enable TGW attachment |
| `config.tgwId` | string | - | Transit Gateway ID |
| `config.routeTablePropagation` | boolean | true | Enable route propagation |
| `externalName` | string | - | Attachment ID to import |
| `managementPolicies` | []string | top-level | Management operations for the attachment |
| `forProvider` | object | {} | Pass-through for attachment forProvider fields (`tags` is the complete tag set) |

### spec.flowLogs

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `enabled` | boolean | false | Enable VPC Flow Logs |
| `config.destination` | string | cloudwatch | `cloudwatch`, `s3` or `kinesis-data-firehose` |
| `config.logDestinationArn` | string | - | Destination ARN; no flow log is rendered without it |
| `config.trafficType` | string | ALL | `ALL`, `ACCEPT`, `REJECT` |
| `config.iamRoleArn` | string | - | IAM role for CloudWatch or cross-account Firehose delivery |
| `externalName` | string | - | Flow log ID to import |
| `managementPolicies` | []string | top-level | Management operations for the flow log |
| `forProvider` | object | {} | Pass-through for flow log forProvider fields (`tags` is the complete tag set) |

### spec.additionalFlowLogs[]

Flow logs of the VPC next to `flowLogs`, with the same fields except `enabled`
(an item is a flow log) and with a `name`:

| Field | Type | Required | Description |
|-------|------|----------|-------------|
| `name` | string | Yes | Key of the flow log; the resource is `{network}-flow-log-{name}` |
| `config.logDestinationArn` | string | Yes | Destination ARN |
| `config.destination`, `config.trafficType`, `config.iamRoleArn` | string | No | As in `spec.flowLogs` |
| `externalName`, `managementPolicies`, `forProvider` | | No | As in `spec.flowLogs` |

### spec.vpcEndpoints[]

```yaml
spec:
  vpcEndpoints:
    - name: s3
      serviceName: com.amazonaws.us-east-2.s3
      routeTables: [public, private-a]
    - name: ecr-api
      type: Interface
      serviceName: com.amazonaws.us-east-2.ecr.api
      subnets: [private-a]
      securityGroupIds: [sg-0123456789abcdef0]
      privateDnsEnabled: true
```

| Field | Type | Default | Description |
|-------|------|---------|-------------|
| `name` | string | required | Key of the endpoint; the resource is `{network}-endpoint-{name}` |
| `type` | string | Gateway | `Gateway`, `Interface` or `GatewayLoadBalancer` |
| `serviceName` | string | required | Full service name |
| `routeTables` | []string | [] | Gateway: route table keys, as in `routeTables.externalNames` |
| `subnets` | []string | [] | Other types: names of listed subnets, or `{tier}-{az}` with `subnetLayout` |
| `securityGroupIds` | []string | [] | Interface: security group IDs |
| `privateDnsEnabled` | boolean | - | Interface: resolve the service's DNS name to the endpoint (a new endpoint has it off when omitted) |
| `externalName` | string | - | Endpoint ID to import, with its associations |
| `managementPolicies` | []string | top-level | Management operations for the endpoint and its associations |
| `forProvider` | object | {} | Pass-through for the endpoint, e.g. `policy`, `ipAddressType`, `tags` (the complete tag set) |

AWS gives a new interface endpoint the VPC's default security group, and the
groups in `securityGroupIds` are added to it. Remove the default group in AWS if
the endpoint should not have it.

The provider can swap the default group for one of yours
(`replaceDefaultAssociation: true` on that group's association), but the Network
always states `false`. With `true`, an association is created only while the
default group is still on the endpoint, puts the default group back when it is
deleted, and can be on one group per endpoint; and the provider refuses to
change the field on an association that exists, imported ones included.

Use provider-aws-ec2 v2.7.0 or later with `routeTables` or `subnets`. Up to
v2.6.0 the provider changes the external name of these associations on every
reconcile, and deletes and recreates them.

## Status

The Network exposes observed state in `status`:

```yaml
status:
  ready: true
  ipam:  # Only present when using IPAM
    ipv4:
      cidr: "10.100.0.0/16"
    ipv6Ula:
      cidr: "fd00:dead:beef::/56"
    ipv6Gua:
      cidr: "2600:1f18:abc::/56"
    resourcePlanning:
      ipv4PoolId: ipam-pool-vpc-ipv4-abc123
      ipv6PoolId: ipam-pool-vpc-ipv6-def456
  network:
    name: my-network
    region: us-east-1
    vpcId: vpc-abc123
    cidr:
      ipv4: "10.100.0.0/16"
      ipv6Ula: "fd00:dead:beef::/56"
      ipv6Gua: "2600:1f18:abc::/56"
      ipv6AmazonProvided: "2600:1f18:abc::/56"  # If using Amazon-provided
      ipv4Secondary:  # If using vpc.secondaryCidrs
        - name: pods
          id: vpc-cidr-assoc-abc123
          cidr: "100.64.0.0/16"
    availabilityZones:
      - us-east-1a
      - us-east-1b
    subnets:
      public:
        - name: my-network-public-a
          id: subnet-pub-a
          availabilityZone: us-east-1a
          ipv4CidrBlock: "10.100.0.0/24"
          ipv6CidrBlock: "fd00:dead:beef::/64"
      private:
        - name: my-network-private-a
          id: subnet-priv-a
          availabilityZone: us-east-1a
          ipv4CidrBlock: "10.100.16.0/20"
          ipv6CidrBlock: "fd00:dead:beef:100::/64"
    routeTables:
      public:
        - name: my-network-public
          id: rtb-pub
      private:
        - name: my-network-private-rt-a
          id: rtb-priv-a
          availabilityZone: us-east-1a
    natGateways:
      - name: my-network-nat-a
        id: nat-abc123
        availabilityZone: us-east-1a
        eipAllocationId: eipalloc-abc123
    internetGateway:
      id: igw-abc123
    egressOnlyInternetGateway:
      id: eigw-abc123
    transitGatewayAttachment:
      id: tgw-attach-abc123
      state: available
    vpcEndpoints:
      - name: s3
        id: vpce-abc123
```

## License

Apache-2.0

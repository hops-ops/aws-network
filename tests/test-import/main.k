import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# =============================================================================
# Import of existing networks: what a listed (spec.subnets) Network renders,
# and the spellings and switches an import must be able to state exactly.
#
# In assertResources a key in parentheses is evaluated as a JMESPath expression
# against the rendered resource; these tests use that to assert absence.
# =============================================================================

_ec2 = "ec2.aws.m.upbound.io/v1beta1"
_observe = ["Observe"]
_ready = [{type = "Ready", status = "True"}, {type = "Synced", status = "True"}]

_test = lambda name: str, xr: any, observed: [any], assertions: [any] -> any {
    metav1alpha1.CompositionTest {
        metadata.name = name
        spec = {
            compositionPath = "apis/networks/composition.yaml"
            xrdPath = "apis/networks/definition.yaml"
            timeoutSeconds = 120
            validate = True
            xr = xr
            observedResources = observed
            assertResources = assertions
        }
    }
}

_network = lambda name: str, spec: any -> any {
    {
        apiVersion = "aws.hops.ops.com.ai/v1alpha1"
        kind = "Network"
        metadata = {name = name, namespace = "default"}
        spec = spec
    }
}

# An observed VPC that reports the given IPv6 /56, as EC2 spells it.
_observedVpc = lambda name: str, ipv6Cidr: str -> any {
    {
        apiVersion = _ec2
        kind = "VPC"
        metadata = {name = name, namespace = "default", annotations = {"crossplane.io/composition-resource-name" = "vpc"}}
        status = {conditions = _ready, atProvider = {id = "vpc-test123", cidrBlock = "10.0.0.0/16", ipv6CidrBlock = ipv6Cidr}}
    }
}

_imported = lambda kind: str, name: str, externalName: str, forProvider: any -> any {
    {
        apiVersion = _ec2
        kind = kind
        metadata = {name = name, annotations = {"crossplane.io/external-name" = externalName}}
        spec = {managementPolicies = _observe, forProvider = forProvider}
    }
}

_subnet = lambda name: str, forProvider: any -> any {
    {apiVersion = _ec2, kind = "Subnet", metadata.name = name, spec.forProvider = forProvider}
}

# -----------------------------------------------------------------------------
# The shape the layout cannot hold: public in zone a only, private in a and b,
# an IPv6 /64 on every subnet, one NAT gateway. Observe-only, every ID given.
# -----------------------------------------------------------------------------
_liveShape = _test("import-listed-subnets-observe-only", _network("scan", {
    managementPolicies = _observe
    region = "us-east-2"
    vpc = {cidr = "10.20.0.0/16", externalName = "vpc-0123456789abcdef0", ipv6.amazonProvided.enabled = True}
    subnets = [
        {name = "scan-public-a", externalName = "subnet-0aaa", cidr = "10.20.0.0/24", availabilityZone = "a", public = True, ipv6 = {amazonProvidedCidr = "2600:1f16:abc::/64", assignAddressOnCreation = False}}
        {name = "scan-private-a", externalName = "subnet-0bbb", cidr = "10.20.16.0/20", availabilityZone = "a", public = False, ipv6 = {amazonProvidedCidr = "2600:1f16:abc:1::/64", assignAddressOnCreation = False}}
        {name = "scan-private-b", externalName = "subnet-0ccc", cidr = "10.20.32.0/20", availabilityZone = "b", public = False, ipv6 = {amazonProvidedCidr = "2600:1f16:abc:2::/64", assignAddressOnCreation = True}}
    ]
    internetGateway.externalName = "igw-0123"
    egressOnlyInternetGateway.externalName = "eigw-0123"
    routeTables = {
        externalNames = {public = "rtb-0pub", "private-a" = "rtb-0pra", "private-b" = "rtb-0prb"}
        associationExternalNames = {"scan-public-a" = "rtbassoc-0aaa", "scan-private-a" = "rtbassoc-0bbb", "scan-private-b" = "rtbassoc-0ccc"}
    }
    nat = {enabled = True, strategy = "SingleAz", externalNames.a = "nat-0123", eipExternalNames.a = "eipalloc-0123"}
}), [], [
    _imported("VPC", "scan", "vpc-0123456789abcdef0", {cidrBlock = "10.20.0.0/16", assignGeneratedIpv6CidrBlock = True})
    _imported("Subnet", "scan-public-a", "subnet-0aaa", {
        availabilityZone = "us-east-2a", cidrBlock = "10.20.0.0/24", mapPublicIpOnLaunch = True
        ipv6CidrBlock = "2600:1f16:abc::/64", assignIpv6AddressOnCreation = False
    })
    _imported("Subnet", "scan-private-a", "subnet-0bbb", {
        availabilityZone = "us-east-2a", cidrBlock = "10.20.16.0/20", mapPublicIpOnLaunch = False
        ipv6CidrBlock = "2600:1f16:abc:1::/64", assignIpv6AddressOnCreation = False
    })
    _imported("Subnet", "scan-private-b", "subnet-0ccc", {
        availabilityZone = "us-east-2b", cidrBlock = "10.20.32.0/20", mapPublicIpOnLaunch = False
        ipv6CidrBlock = "2600:1f16:abc:2::/64", assignIpv6AddressOnCreation = True
    })
    _imported("InternetGateway", "scan", "igw-0123", {vpcIdRef.name = "scan"})
    _imported("EgressOnlyInternetGateway", "scan", "eigw-0123", {vpcIdRef.name = "scan"})
    _imported("RouteTable", "scan-public", "rtb-0pub", {vpcIdRef.name = "scan"})
    _imported("RouteTable", "scan-private-rt-a", "rtb-0pra", {vpcIdRef.name = "scan"})
    _imported("RouteTable", "scan-private-rt-b", "rtb-0prb", {vpcIdRef.name = "scan"})
    _imported("RouteTableAssociation", "scan-public-a-rta", "rtbassoc-0aaa", {routeTableIdRef.name = "scan-public", subnetIdRef.name = "scan-public-a"})
    _imported("RouteTableAssociation", "scan-private-a-rta", "rtbassoc-0bbb", {routeTableIdRef.name = "scan-private-rt-a", subnetIdRef.name = "scan-private-a"})
    _imported("RouteTableAssociation", "scan-private-b-rta", "rtbassoc-0ccc", {routeTableIdRef.name = "scan-private-rt-b", subnetIdRef.name = "scan-private-b"})
    _imported("EIP", "scan-nat-eip-a", "eipalloc-0123", {domain = "vpc"})
    _imported("NATGateway", "scan-nat-a", "nat-0123", {subnetIdRef.name = "scan-public-a", allocationIdRef.name = "scan-nat-eip-a"})
    # Routes take no external name: the provider derives it from table and destination.
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-public-default-ipv4", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-public", gatewayIdRef.name = "scan"}}}
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-public-default-ipv6", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-public", gatewayIdRef.name = "scan"}}}
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-rt-private-a-default-ipv4", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-private-rt-a", natGatewayIdRef.name = "scan-nat-a"}}}
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-rt-private-b-default-ipv4", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-private-rt-b", natGatewayIdRef.name = "scan-nat-a"}}}
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-rt-private-a-default-ipv6", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-private-rt-a", egressOnlyGatewayIdRef.name = "scan"}}}
    {apiVersion = _ec2, kind = "Route", metadata.name = "scan-rt-private-b-default-ipv6", spec = {managementPolicies = _observe, forProvider = {routeTableIdRef.name = "scan-private-rt-b", egressOnlyGatewayIdRef.name = "scan"}}}
    # Exactly the listed resources: one NAT gateway, three subnets, three route tables.
    {
        apiVersion = "aws.hops.ops.com.ai/v1alpha1"
        kind = "Network"
        metadata.name = "scan"
        "(length(spec.crossplane.resourceRefs[?kind == 'Subnet']))" = 3
        "(length(spec.crossplane.resourceRefs[?kind == 'RouteTable']))" = 3
        "(length(spec.crossplane.resourceRefs[?kind == 'NATGateway']))" = 1
    }
])

# -----------------------------------------------------------------------------
# Listed subnets and IPv6
# -----------------------------------------------------------------------------
_listed = lambda name: str, subnets: [any] -> any {
    _network(name, {region = "us-east-1", vpc.cidr = "10.0.0.0/16", subnets = subnets})
}

_listedIpv6 = [
    # No IPv6 stated: no IPv6 field is rendered (as before).
    _test("listed-subnet-without-ipv6", _listed("plain", [
        {name = "plain-public-a", availabilityZone = "a", cidr = "10.0.0.0/24", public = True}
        {name = "plain-private-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
    ]), [], [
        _subnet("plain-public-a", {cidrBlock = "10.0.0.0/24", "(contains(keys(@), 'ipv6CidrBlock'))" = False, "(contains(keys(@), 'assignIpv6AddressOnCreation'))" = False})
        _subnet("plain-private-a", {cidrBlock = "10.0.16.0/20", "(contains(keys(@), 'ipv6CidrBlock'))" = False, "(contains(keys(@), 'assignIpv6AddressOnCreation'))" = False})
    ])
    # A /64 without the switch renders what layout mode renders: assignment on.
    # ULA wins when both are written. The switch alone renders nothing.
    _test("listed-subnet-ipv6-defaults", _listed("v6", [
        {name = "v6-ula", availabilityZone = "a", cidr = "10.0.16.0/20", ipv6.ulaCidr = "fd00:1234:5678:10::/64"}
        {name = "v6-amazon", availabilityZone = "b", cidr = "10.0.32.0/20", ipv6.amazonProvidedCidr = "2600:1f16:abc:1::/64"}
        {name = "v6-both", availabilityZone = "c", cidr = "10.0.48.0/20", ipv6 = {ulaCidr = "fd00:1234:5678:30::/64", amazonProvidedCidr = "2600:1f16:abc:3::/64"}}
        {name = "v6-switch-only", availabilityZone = "a", cidr = "10.0.64.0/20", ipv6.assignAddressOnCreation = True}
    ]), [], [
        _subnet("v6-ula", {ipv6CidrBlock = "fd00:1234:5678:10::/64", assignIpv6AddressOnCreation = True})
        _subnet("v6-amazon", {ipv6CidrBlock = "2600:1f16:abc:1::/64", assignIpv6AddressOnCreation = True})
        _subnet("v6-both", {ipv6CidrBlock = "fd00:1234:5678:30::/64", assignIpv6AddressOnCreation = True})
        _subnet("v6-switch-only", {"(contains(keys(@), 'ipv6CidrBlock'))" = False, "(contains(keys(@), 'assignIpv6AddressOnCreation'))" = False})
    ])
]

# -----------------------------------------------------------------------------
# Layout mode: every computed /64 is spelled as EC2 reports it.
# -----------------------------------------------------------------------------
_layoutIpv6 = lambda name: str, vpcIpv6: any, observedCidr: str, expected: {str:str} -> any {
    _test("layout-ipv6-canonical-" + name, _network(name, {
        region = "us-east-1"
        vpc = {cidr = "10.0.0.0/16", ipv6 = vpcIpv6}
        subnetLayout.availabilityZones = ["a", "b"]
    }), [_observedVpc(name, observedCidr)], [
        _subnet(name + "-" + subnet, {ipv6CidrBlock = cidr, assignIpv6AddressOnCreation = True}) for subnet, cidr in expected
    ])
}

_canonical = [
    # Fourth group zero: the first /64 has no ":0" before "::".
    _layoutIpv6("amazon-zero-group", {amazonProvided.enabled = True}, "2600:1f16:abc::/56", {
        "public-a" = "2600:1f16:abc::/64", "public-b" = "2600:1f16:abc:1::/64"
        "private-a" = "2600:1f16:abc:2::/64", "private-b" = "2600:1f16:abc:3::/64"
    })
    # Third and fourth groups zero: a single zero group is written "0", never "::".
    _layoutIpv6("ula-two-zero-groups", {ula = {enabled = True, cidr = "fd00:100::/56"}}, "fd00:100::/56", {
        "private-a" = "fd00:100::/64", "private-b" = "fd00:100:0:1::/64"
    })
    # Fourth group non-zero: unchanged, with and without a leading hex digit.
    _layoutIpv6("amazon-four-digits", {amazonProvided.enabled = True}, "2600:1f26:45:8100::/56", {
        "public-a" = "2600:1f26:45:8100::/64", "public-b" = "2600:1f26:45:8101::/64"
        "private-a" = "2600:1f26:45:8102::/64", "private-b" = "2600:1f26:45:8103::/64"
    })
    _layoutIpv6("amazon-three-digits", {amazonProvided.enabled = True}, "2600:1f26:45:100::/56", {
        "public-a" = "2600:1f26:45:100::/64", "private-b" = "2600:1f26:45:103::/64"
    })
    # Not what EC2 writes, still normalised: upper case, leading zeros, full form.
    _layoutIpv6("uncompressed-input", {amazonProvided.enabled = True}, "2600:1F16:0ABC:0000:0:0:0:0/56", {
        "public-a" = "2600:1f16:abc::/64", "private-b" = "2600:1f16:abc:3::/64"
    })
]

# -----------------------------------------------------------------------------
# Association external names: by subnet name first, then "{tier}-{az}".
# -----------------------------------------------------------------------------
_associations = _test("association-external-names-by-subnet-name", _network("rta", {
    region = "us-east-1"
    vpc.cidr = "10.0.0.0/16"
    subnets = [
        {name = "rta-public-a", availabilityZone = "a", cidr = "10.0.0.0/24", public = True}
        {name = "rta-app-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
        {name = "rta-data-a", availabilityZone = "a", cidr = "10.0.32.0/20"}
        {name = "rta-app-b", availabilityZone = "b", cidr = "10.0.48.0/20"}
    ]
    routeTables.associationExternalNames = {
        "public-a" = "rtbassoc-public-a"
        "rta-app-a" = "rtbassoc-app-a"
        "rta-data-a" = "rtbassoc-data-a"
        "private-b" = "rtbassoc-private-b"
    }
}), [], [
    {apiVersion = _ec2, kind = "RouteTableAssociation", metadata = {name = "rta-public-a-rta", annotations = {"crossplane.io/external-name" = "rtbassoc-public-a"}}}
    # Two private subnets in one zone: distinct associations, one shared route table.
    {apiVersion = _ec2, kind = "RouteTableAssociation", metadata = {name = "rta-app-a-rta", annotations = {"crossplane.io/external-name" = "rtbassoc-app-a"}}, spec.forProvider.routeTableIdRef.name = "rta-private-rt-a"}
    {apiVersion = _ec2, kind = "RouteTableAssociation", metadata = {name = "rta-data-a-rta", annotations = {"crossplane.io/external-name" = "rtbassoc-data-a"}}, spec.forProvider.routeTableIdRef.name = "rta-private-rt-a"}
    {apiVersion = _ec2, kind = "RouteTableAssociation", metadata = {name = "rta-app-b-rta", annotations = {"crossplane.io/external-name" = "rtbassoc-private-b"}}, spec.forProvider.routeTableIdRef.name = "rta-private-rt-b"}
])

# -----------------------------------------------------------------------------
# An explicit false is honoured; an absent key keeps the default (true).
# -----------------------------------------------------------------------------
_layoutTiers = lambda name: str, layout: any, subnets: int, tiers: [str], absent: [str] -> any {
    _test("layout-tier-" + name, _network(name, {
        region = "us-east-1"
        vpc.cidr = "10.0.0.0/16"
        subnetLayout = layout | {availabilityZones = ["a", "b"]}
    }), [], [{
        apiVersion = "aws.hops.ops.com.ai/v1alpha1"
        kind = "Network"
        metadata.name = name
        "(length(spec.crossplane.resourceRefs[?kind == 'Subnet']))" = subnets
        status.network.subnets = {"(contains(keys(@), '${tier}'))": True for tier in tiers} | {"(contains(keys(@), '${tier}'))": False for tier in absent}
    }])
}

_explicitFalse = [
    _layoutTiers("private-false", {private.enabled = False}, 2, ["public"], ["private"])
    _layoutTiers("public-false", {public.enabled = False}, 2, ["private"], ["public"])
    _layoutTiers("both-absent", {}, 4, ["public", "private"], [])
    _layoutTiers("both-true", {public.enabled = True, private.enabled = True}, 4, ["public", "private"], [])
    _test("vpc-dns-explicit-false", _network("dns-off", {
        region = "us-east-1"
        vpc = {cidr = "10.0.0.0/16", forProvider = {enableDnsHostnames = False, enableDnsSupport = False}}
    }), [], [{apiVersion = _ec2, kind = "VPC", metadata.name = "dns-off", spec.forProvider = {enableDnsHostnames = False, enableDnsSupport = False}}])
    _test("vpc-dns-one-false", _network("dns-mixed", {
        region = "us-east-1"
        vpc = {cidr = "10.0.0.0/16", forProvider.enableDnsHostnames = False}
    }), [], [{apiVersion = _ec2, kind = "VPC", metadata.name = "dns-mixed", spec.forProvider = {enableDnsHostnames = False, enableDnsSupport = True}}])
]

# -----------------------------------------------------------------------------
# Strings render intact: a value with ": ", and names that read as a number or
# a boolean when left unquoted (all legal Kubernetes names).
# -----------------------------------------------------------------------------
_tags = {Description = "prod: main vpc", CostCenter = "0042", Enabled = "true"}

_strings = [
    _test("strings-tag-values-intact", _network("tagged", {
        region = "us-east-1"
        vpc.cidr = "10.0.0.0/16"
        tags = _tags
        nat.enabled = True
        subnets = [
            {name = "tagged-public-a", availabilityZone = "a", cidr = "10.0.0.0/24", public = True}
            {name = "tagged-private-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
        ]
    }), [], [
        {apiVersion = _ec2, kind = k, metadata.name = n, spec.forProvider.tags = _tags} for k, n in {
            VPC = "tagged", Subnet = "tagged-private-a", InternetGateway = "tagged"
            RouteTable = "tagged-private-rt-a", EIP = "tagged-nat-eip-a", NATGateway = "tagged-nat-a"
        }
    ])
    _test("strings-numeric-and-boolean-names", _network("1234", {
        region = "us-east-1"
        providerConfigRef.name = "123456789012"
        vpc.cidr = "10.0.0.0/16"
        nat.enabled = True
        subnets = [
            {name = "on", availabilityZone = "a", cidr = "10.0.0.0/24", public = True}
            {name = "5678", availabilityZone = "a", cidr = "10.0.16.0/20"}
        ]
    }), [], [
        {apiVersion = _ec2, kind = "VPC", metadata.name = "1234", spec = {providerConfigRef.name = "123456789012", forProvider.tags.Name = "1234"}}
        {apiVersion = _ec2, kind = "InternetGateway", metadata.name = "1234", spec.forProvider.vpcIdRef.name = "1234"}
        {apiVersion = _ec2, kind = "Subnet", metadata.name = "on", spec = {providerConfigRef.name = "123456789012", forProvider.vpcIdRef.name = "1234"}}
        {apiVersion = _ec2, kind = "Subnet", metadata.name = "5678", spec.forProvider.tags.Name = "5678"}
        {apiVersion = _ec2, kind = "NATGateway", metadata.name = "1234-nat-a", spec.forProvider.subnetIdRef.name = "on"}
        {apiVersion = _ec2, kind = "RouteTableAssociation", metadata.name = "5678-rta", spec.forProvider.subnetIdRef.name = "5678"}
        {
            apiVersion = "aws.hops.ops.com.ai/v1alpha1"
            kind = "Network"
            metadata.name = "1234"
            status.network = {name = "1234", subnets = {public = [{name = "on"}], private = [{name = "5678"}]}}
        }
    ])
]

items = [_liveShape] + _listedIpv6 + _canonical + [_associations] + _explicitFalse + _strings

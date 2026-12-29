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

# -----------------------------------------------------------------------------
# Transit gateway attachment, flow log, planning pool CIDR: AWS assigns their
# identifiers, so an import states them. The attachment's and the flow log's
# management policies follow the Network unless stated.
# -----------------------------------------------------------------------------
_noExternalName = {"(contains(keys(metadata.annotations), 'crossplane.io/external-name'))" = False}
_attached = lambda name: str, extra: any -> any {
    _network(name, {
        region = "us-east-1"
        vpc.cidr = "10.0.0.0/16"
        subnetLayout.availabilityZones = ["a", "b"]
    } | extra)
}

_attachments = [
    _test("import-transit-gateway-attachment-and-flow-log", _attached("att", {
        managementPolicies = _observe
        transitGateway = {enabled = True, externalName = "tgw-attach-0123456789abcdef0", config.tgwId = "tgw-0123"}
        flowLogs = {
            enabled = True, externalName = "fl-0123456789abcdef0"
            config = {destination = "cloudwatch", logDestinationArn = "arn:aws:logs:us-east-1:123456789012:log-group:flow", iamRoleArn = "arn:aws:iam::123456789012:role/flow", trafficType = "REJECT"}
        }
    }), [_observedVpc("att", "")], [
        _imported("TransitGatewayVPCAttachment", "att-tgw-attachment", "tgw-attach-0123456789abcdef0", {
            transitGatewayId = "tgw-0123", vpcIdRef.name = "att"
            subnetIdRefs = [{name = "att-private-a"}, {name = "att-private-b"}], "(length(subnetIdRefs))" = 2
        })
        _imported("FlowLog", "att-flow-log", "fl-0123456789abcdef0", {
            vpcIdRef.name = "att", trafficType = "REJECT", logDestinationType = "cloud-watch-logs"
            logDestination = "arn:aws:logs:us-east-1:123456789012:log-group:flow", iamRoleArn = "arn:aws:iam::123456789012:role/flow"
        })
    ])
    # Their own policies win over the Network's; without an external name none is rendered.
    _test("transit-gateway-attachment-and-flow-log-own-policies", _attached("own", {
        transitGateway = {enabled = True, managementPolicies = _observe, config.tgwId = "tgw-0123"}
        flowLogs = {enabled = True, managementPolicies = ["Observe", "Update"], config = {destination = "s3", logDestinationArn = "arn:aws:s3:::own-flow-logs"}}
    }), [_observedVpc("own", "")], [
        {apiVersion = _ec2, kind = "TransitGatewayVPCAttachment", metadata.name = "own-tgw-attachment", spec.managementPolicies = _observe} | _noExternalName
        {apiVersion = _ec2, kind = "FlowLog", metadata.name = "own-flow-log", spec = {managementPolicies = ["Observe", "Update"], forProvider.logDestinationType = "s3"}} | _noExternalName
        {apiVersion = _ec2, kind = "VPC", metadata.name = "own", spec.managementPolicies = ["*"]}
    ])
    _test("transit-gateway-attachment-and-flow-log-default-policies", _attached("dfl", {
        transitGateway = {enabled = True, config.tgwId = "tgw-0123"}
        flowLogs = {enabled = True, config.logDestinationArn = "arn:aws:logs:us-east-1:123456789012:log-group:flow"}
    }), [_observedVpc("dfl", "")], [
        {apiVersion = _ec2, kind = "TransitGatewayVPCAttachment", metadata.name = "dfl-tgw-attachment", spec.managementPolicies = ["*"]} | _noExternalName
        {apiVersion = _ec2, kind = "FlowLog", metadata.name = "dfl-flow-log", spec.managementPolicies = ["*"]} | _noExternalName
    ])
]

# A Network whose layout subnets take their ranges from a planning pool it
# creates itself, once the VPC, the pool and the CIDR provisioned to it are
# observed. `planning` and `layout` add to those two parts of the spec.
_planned = lambda name: str, planning: any, layout: any -> any {
    _network(name, {
        managementPolicies = _observe
        region = "us-east-1"
        ipam = {
            ipv4 = {enabled = True, poolId = "ipam-pool-0regional", netmaskLength = 16}
            resourcePlanning.ipv4 = {enabled = True, scopeId = "ipam-scope-0123", externalName = "ipam-pool-0planning"} | planning
        }
        vpc.externalName = "vpc-0789"
        subnetLayout = {
            availabilityZones = ["a"]
            externalNames = {"public-a" = "subnet-0pub", "private-a" = "subnet-0pri"}
        } | layout
    })
}
_observedPlanning = lambda name: str, resource: str, kind: str, atProvider: any -> any {
    {
        apiVersion = _ec2
        kind = kind
        metadata = {name = name, namespace = "default", annotations = {"crossplane.io/composition-resource-name" = resource}}
        status = {conditions = _ready, atProvider = atProvider}
    }
}
_plannedObserved = lambda name: str -> [any] {
    [
        _observedPlanning(name, "vpc", "VPC", {id = "vpc-0789", cidrBlock = "10.100.0.0/16", ownerId = "123456789012"})
        _observedPlanning(name + "-ipv4-planning", "ipam-planning-ipv4", "VPCIpamPool", {id = "ipam-pool-0planning"})
        _observedPlanning(name + "-ipv4-planning-cidr", "ipam-planning-ipv4-cidr", "VPCIpamPoolCidr", {id = "10.100.0.0/16_ipam-pool-0planning"})
    ]
}

_planningCidr = [
    _test("import-planning-pool-cidr", _planned("cidr", {cidrExternalName = "10.100.0.0/16_ipam-pool-0planning"}, {}), _plannedObserved("cidr"), [
        _imported("VPCIpamPool", "cidr-ipv4-planning", "ipam-pool-0planning", {sourceIpamPoolId = "ipam-pool-0regional"})
        _imported("VPCIpamPoolCidr", "cidr-ipv4-planning-cidr", "10.100.0.0/16_ipam-pool-0planning", {cidr = "10.100.0.0/16", ipamPoolIdRef.name = "cidr-ipv4-planning"})
        _imported("Subnet", "cidr-public-a", "subnet-0pub", {ipv4IpamPoolId = "ipam-pool-0planning"})
    ])
    # Not stated: no external name, as before.
    _test("planning-pool-cidr-without-external-name", _planned("nocidr", {}, {}), _plannedObserved("nocidr"), [
        {apiVersion = _ec2, kind = "VPCIpamPoolCidr", metadata.name = "nocidr-ipv4-planning-cidr", spec.managementPolicies = _observe} | _noExternalName
    ])
]

# -----------------------------------------------------------------------------
# Exact tags: forProvider.tags is the whole tag set of one resource. Nothing is
# stamped on it (no Name, no hops.ops.com.ai/*, no kubernetes.io/role/*) and no
# top-level spec.tags reach it.
# -----------------------------------------------------------------------------
# Tags as a live account holds them: the provider's own crossplane-* tags, a
# value that reads as a boolean, one with ": ", an empty one, keys with a
# colon, a slash and a space, a key and values that read as numbers.
_liveTags = lambda which: str -> {str:str} {
    {
        "crossplane-kind" = "${which}.ec2.aws.upbound.io"
        "crossplane-name" = "legacy-${which}"
        "crossplane-providerconfig" = "default"
        Enabled = "true"
        Description = "prod: main ${which}"
        Empty = ""
        "team:owner" = "platform / core"
        "kubernetes.io/cluster/prod" = "shared"
        "cost center" = "0042"
        "123" = "1e3"
    }
}

# Every stated tag and no other key. length() of a missing map is an error, so
# this also tells an empty tag map from none.
_only = lambda tags: {str:str} -> any {
    {tags = tags, "(length(tags))" = len(tags)}
}

_tagged = lambda kind: str, name: str, forProvider: any -> any {
    {apiVersion = _ec2, kind = kind, metadata.name = name, spec.forProvider = forProvider}
}

# How many of each tagged kind the XR composes: none escapes the assertions.
_composed = lambda name: str, counts: {str:int} -> any {
    {
        apiVersion = "aws.hops.ops.com.ai/v1alpha1"
        kind = "Network"
        metadata.name = name
    } | {"(length(spec.crossplane.resourceRefs[?kind == '${kind}']))": count for kind, count in counts}
}

# What the Foundation merges into every network's top-level tags.
_foundationTag = {"hops.ops.com.ai/foundation" = "acme"}

_exactListed = _test("exact-tags-listed-observe-only", _network("scan", {
    managementPolicies = _observe
    region = "us-east-2"
    tags = _foundationTag
    vpc = {
        cidr = "10.20.0.0/16", externalName = "vpc-0123", ipv6.amazonProvided.enabled = True
        forProvider.tags = _liveTags("vpc")
    }
    subnets = [
        {name = "scan-public-a", externalName = "subnet-0aaa", cidr = "10.20.0.0/24", availabilityZone = "a", public = True, forProvider.tags = _liveTags("public-a")}
        {name = "scan-private-a", externalName = "subnet-0bbb", cidr = "10.20.16.0/20", availabilityZone = "a", forProvider.tags = {}}
        {name = "scan-private-b", externalName = "subnet-0ccc", cidr = "10.20.32.0/20", availabilityZone = "b", forProvider.tags = {Name = "legacy private b"}}
    ]
    internetGateway = {externalName = "igw-0123", forProvider.tags = _liveTags("igw")}
    egressOnlyInternetGateway = {externalName = "eigw-0123", forProvider.tags = _liveTags("eigw")}
    routeTables = {
        externalNames = {public = "rtb-0pub", "private-a" = "rtb-0pra", "private-b" = "rtb-0prb"}
        forProvider = {public.tags = _liveTags("rt-public"), "private-a" = {tags = _liveTags("rt-private-a")}, "private-b" = {tags = {}}}
    }
    nat = {
        enabled = True, strategy = "SingleAz", externalNames.a = "nat-0123", eipExternalNames.a = "eipalloc-0123"
        forProvider.a.tags = _liveTags("nat"), eipForProvider.a.tags = {}
    }
    transitGateway = {enabled = True, externalName = "tgw-attach-0123", config.tgwId = "tgw-0123", forProvider.tags = _liveTags("tgw-attachment")}
    flowLogs = {enabled = True, externalName = "fl-0123", config = {destination = "s3", logDestinationArn = "arn:aws:s3:::scan-flow-logs"}, forProvider.tags = _liveTags("flow-log")}
}), [_observedVpc("scan", "2600:1f16:abc::/56")], [
    _imported("VPC", "scan", "vpc-0123", _only(_liveTags("vpc")))
    _imported("Subnet", "scan-public-a", "subnet-0aaa", _only(_liveTags("public-a")))
    _imported("Subnet", "scan-private-a", "subnet-0bbb", _only({}))
    _imported("Subnet", "scan-private-b", "subnet-0ccc", _only({Name = "legacy private b"}))
    _imported("InternetGateway", "scan", "igw-0123", _only(_liveTags("igw")))
    _imported("EgressOnlyInternetGateway", "scan", "eigw-0123", _only(_liveTags("eigw")))
    _imported("RouteTable", "scan-public", "rtb-0pub", _only(_liveTags("rt-public")))
    _imported("RouteTable", "scan-private-rt-a", "rtb-0pra", _only(_liveTags("rt-private-a")))
    _imported("RouteTable", "scan-private-rt-b", "rtb-0prb", _only({}))
    _imported("EIP", "scan-nat-eip-a", "eipalloc-0123", _only({}))
    _imported("NATGateway", "scan-nat-a", "nat-0123", _only(_liveTags("nat")))
    _imported("TransitGatewayVPCAttachment", "scan-tgw-attachment", "tgw-attach-0123", _only(_liveTags("tgw-attachment")))
    _imported("FlowLog", "scan-flow-log", "fl-0123", _only(_liveTags("flow-log")))
    _composed("scan", {
        VPC = 1, Subnet = 3, InternetGateway = 1, EgressOnlyInternetGateway = 1, RouteTable = 3
        EIP = 1, NATGateway = 1, TransitGatewayVPCAttachment = 1, FlowLog = 1, VPCIpamPool = 0
    })
])

_layoutKeys = ["public-a", "public-b", "private-a", "private-b"]

_exactLayout = _test("exact-tags-layout-observe-only", _network("lay", {
    managementPolicies = _observe
    region = "us-east-1"
    tags = _foundationTag
    vpc = {cidr = "10.0.0.0/16", externalName = "vpc-0456", ipv6.amazonProvided.enabled = True, forProvider.tags = {}}
    subnetLayout = {
        availabilityZones = ["a", "b"]
        externalNames = {key: "subnet-0${key}" for key in _layoutKeys}
        forProvider = {key: {tags = _liveTags(key)} for key in _layoutKeys}
    }
    internetGateway = {externalName = "igw-0456", forProvider.tags = _liveTags("igw")}
    egressOnlyInternetGateway = {externalName = "eigw-0456", forProvider.tags = _liveTags("eigw")}
    routeTables = {
        externalNames = {public = "rtb-0pub", "private-a" = "rtb-0pra", "private-b" = "rtb-0prb"}
        forProvider = {key: {tags = _liveTags("rt-${key}")} for key in ["public", "private-a", "private-b"]}
    }
    nat = {
        enabled = True, strategy = "HighlyAvailable"
        externalNames = {a = "nat-0aaa", b = "nat-0bbb"}, eipExternalNames = {a = "eipalloc-0aaa", b = "eipalloc-0bbb"}
        forProvider = {a.tags = _liveTags("nat-a"), b.tags = {}}
        eipForProvider = {a.tags = {}, b.tags = _liveTags("eip-b")}
    }
}), [], [
    _imported("VPC", "lay", "vpc-0456", _only({}))
] + [
    _imported("Subnet", "lay-${key}", "subnet-0${key}", _only(_liveTags(key))) for key in _layoutKeys
] + [
    _imported("InternetGateway", "lay", "igw-0456", _only(_liveTags("igw")))
    _imported("EgressOnlyInternetGateway", "lay", "eigw-0456", _only(_liveTags("eigw")))
    _imported("RouteTable", "lay-public", "rtb-0pub", _only(_liveTags("rt-public")))
    _imported("RouteTable", "lay-private-rt-a", "rtb-0pra", _only(_liveTags("rt-private-a")))
    _imported("RouteTable", "lay-private-rt-b", "rtb-0prb", _only(_liveTags("rt-private-b")))
    _imported("NATGateway", "lay-nat-a", "nat-0aaa", _only(_liveTags("nat-a")))
    _imported("NATGateway", "lay-nat-b", "nat-0bbb", _only({}))
    _imported("EIP", "lay-nat-eip-a", "eipalloc-0aaa", _only({}))
    _imported("EIP", "lay-nat-eip-b", "eipalloc-0bbb", _only(_liveTags("eip-b")))
    _composed("lay", {
        VPC = 1, Subnet = 4, InternetGateway = 1, EgressOnlyInternetGateway = 1, RouteTable = 3
        EIP = 2, NATGateway = 2, TransitGatewayVPCAttachment = 0, FlowLog = 0, VPCIpamPool = 0
    })
])

# Layout subnets from a planning pool the Network itself creates: the pool's
# tags, and those of the subnets that take their ranges from it.
_exactPlanning = _test("exact-tags-planning-pool-observe-only", _planned("plan", {forProvider.tags = _liveTags("planning")}, {
    forProvider = {"public-a" = {tags = _liveTags("public-a")}, "private-a" = {tags = {}}}
}), _plannedObserved("plan"), [
    _imported("VPCIpamPool", "plan-ipv4-planning", "ipam-pool-0planning", _only(_liveTags("planning")))
    _imported("Subnet", "plan-public-a", "subnet-0pub", {ipv4IpamPoolId = "ipam-pool-0planning"} | _only(_liveTags("public-a")))
    _imported("Subnet", "plan-private-a", "subnet-0pri", {ipv4IpamPoolId = "ipam-pool-0planning"} | _only({}))
    _composed("plan", {VPC = 1, Subnet = 2, VPCIpamPool = 1, VPCIpamPoolCidr = 1})
])

# -----------------------------------------------------------------------------
# No forProvider.tags: the stamped tags, exactly as before. Stating tags for
# one resource leaves its neighbours stamped.
# -----------------------------------------------------------------------------
_stamp = {"hops.ops.com.ai/managed" = "true", "hops.ops.com.ai/network" = "stamp", Team = "platform"}
_named = lambda name: str -> {str:str} {
    _stamp | {Name = name}
}
_subnetStamp = lambda name: str, tier: str, az: str, role: str -> {str:str} {
    _named(name) | {"hops.ops.com.ai/tier" = tier, "hops.ops.com.ai/az" = az, "kubernetes.io/role/${role}" = "1"}
}

_stamped = _test("stamped-tags-without-forprovider-tags", _network("stamp", {
    region = "us-east-1"
    tags = {Team = "platform"}
    vpc.cidr = "10.0.0.0/16"
    subnetLayout.availabilityZones = ["a", "b"]
    # Only one route table and one NAT gateway state their tags.
    routeTables.forProvider = {"private-a" = {tags = {Owner = "net"}}}
    nat = {enabled = True, strategy = "HighlyAvailable", forProvider.b.tags = {}}
    transitGateway = {enabled = True, config.tgwId = "tgw-0123"}
    flowLogs = {enabled = True, config.logDestinationArn = "arn:aws:logs:us-east-1:123456789012:log-group:flow"}
}), [_observedVpc("stamp", "")], [
    _tagged("VPC", "stamp", _only(_named("stamp")))
    _tagged("Subnet", "stamp-public-a", _only(_subnetStamp("stamp-public-a", "public", "a", "elb")))
    _tagged("Subnet", "stamp-private-b", _only(_subnetStamp("stamp-private-b", "private", "b", "internal-elb")))
    _tagged("InternetGateway", "stamp", _only(_named("stamp")))
    _tagged("RouteTable", "stamp-public", _only(_named("stamp-public")))
    _tagged("RouteTable", "stamp-private-rt-a", _only({Owner = "net"}))
    _tagged("RouteTable", "stamp-private-rt-b", _only(_named("stamp-private-rt-b")))
    _tagged("EIP", "stamp-nat-eip-a", _only(_named("stamp-nat-eip-a")))
    _tagged("EIP", "stamp-nat-eip-b", _only(_named("stamp-nat-eip-b")))
    _tagged("NATGateway", "stamp-nat-a", _only(_named("stamp-nat-a")))
    _tagged("NATGateway", "stamp-nat-b", _only({}))
    # These two carry no Name tag.
    _tagged("TransitGatewayVPCAttachment", "stamp-tgw-attachment", _only(_stamp))
    _tagged("FlowLog", "stamp-flow-log", _only(_stamp))
])

# -----------------------------------------------------------------------------
# mapPublicIpOnLaunch: the tier's value unless the subnet states its own.
# -----------------------------------------------------------------------------
_mapPublicIp = [
    _test("map-public-ip-listed-subnets", _listed("mpl", [
        {name = "mpl-public-a", availabilityZone = "a", cidr = "10.0.0.0/24", public = True}
        {name = "mpl-public-b", availabilityZone = "b", cidr = "10.0.1.0/24", public = True, forProvider.mapPublicIpOnLaunch = False}
        {name = "mpl-private-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
        {name = "mpl-private-b", availabilityZone = "b", cidr = "10.0.32.0/20", forProvider.mapPublicIpOnLaunch = True}
    ]), [], [
        _subnet("mpl-public-a", {mapPublicIpOnLaunch = True})
        _subnet("mpl-public-b", {mapPublicIpOnLaunch = False, tags = {"hops.ops.com.ai/tier" = "public", "kubernetes.io/role/elb" = "1"}})
        _subnet("mpl-private-a", {mapPublicIpOnLaunch = False})
        _subnet("mpl-private-b", {mapPublicIpOnLaunch = True, tags = {"hops.ops.com.ai/tier" = "private", "kubernetes.io/role/internal-elb" = "1"}})
        # The tier still decides the route table.
        {apiVersion = _ec2, kind = "RouteTableAssociation", metadata.name = "mpl-public-b-rta", spec.forProvider.routeTableIdRef.name = "mpl-public"}
        {apiVersion = _ec2, kind = "RouteTableAssociation", metadata.name = "mpl-private-b-rta", spec.forProvider.routeTableIdRef.name = "mpl-private-rt-b"}
    ])
    _test("map-public-ip-layout-subnets", _network("mpy", {
        region = "us-east-1"
        vpc.cidr = "10.0.0.0/16"
        subnetLayout = {
            availabilityZones = ["a", "b"]
            forProvider = {"public-b" = {mapPublicIpOnLaunch = False}, "private-b" = {mapPublicIpOnLaunch = True}}
        }
    }), [], [
        _subnet("mpy-public-a", {mapPublicIpOnLaunch = True})
        _subnet("mpy-public-b", {mapPublicIpOnLaunch = False, cidrBlock = "10.0.1.0/24", tags.Name = "mpy-public-b"})
        _subnet("mpy-private-a", {mapPublicIpOnLaunch = False})
        _subnet("mpy-private-b", {mapPublicIpOnLaunch = True, cidrBlock = "10.0.32.0/20", tags.Name = "mpy-private-b"})
    ])
]

# -----------------------------------------------------------------------------
# forProvider is a pass-through: a field the package does not set is rendered
# as stated, and a stated field replaces the package's value.
# -----------------------------------------------------------------------------
_passThrough = _test("forprovider-pass-through", _network("pass", {
    region = "us-east-1"
    vpc = {cidr = "10.0.0.0/16", forProvider = {instanceTenancy = "dedicated", enableNetworkAddressUsageMetrics = True}}
    subnets = [
        {name = "pass-public-a", availabilityZone = "a", cidr = "10.0.0.0/24", public = True, forProvider.privateDnsHostnameTypeOnLaunch = "resource-name"}
        {name = "pass-private-a", availabilityZone = "a", cidr = "10.0.16.0/20", forProvider.enableDns64 = True}
    ]
    nat = {enabled = True, forProvider.a.connectivityType = "private", eipForProvider.a.domain = "standard"}
    # A live attachment sits in the subnets it was given, not in every private one.
    transitGateway = {enabled = True, config.tgwId = "tgw-0123", forProvider = {subnetIdRefs = [{name = "pass-private-a"}], applianceModeSupport = "enable"}}
    flowLogs = {enabled = True, config.logDestinationArn = "arn:aws:logs:us-east-1:123456789012:log-group:flow", forProvider.maxAggregationInterval = 60}
}), [_observedVpc("pass", "")], [
    _tagged("VPC", "pass", {
        instanceTenancy = "dedicated", enableNetworkAddressUsageMetrics = True
        enableDnsHostnames = True, enableDnsSupport = True, cidrBlock = "10.0.0.0/16", tags.Name = "pass"
    })
    _tagged("Subnet", "pass-public-a", {privateDnsHostnameTypeOnLaunch = "resource-name", mapPublicIpOnLaunch = True, tags.Name = "pass-public-a"})
    _tagged("Subnet", "pass-private-a", {enableDns64 = True, mapPublicIpOnLaunch = False})
    _tagged("NATGateway", "pass-nat-a", {connectivityType = "private", tags.Name = "pass-nat-a"})
    _tagged("EIP", "pass-nat-eip-a", {domain = "standard", tags.Name = "pass-nat-eip-a"})
    _tagged("TransitGatewayVPCAttachment", "pass-tgw-attachment", {
        transitGatewayId = "tgw-0123", applianceModeSupport = "enable"
        subnetIdRefs = [{name = "pass-private-a"}], "(length(subnetIdRefs))" = 1
    })
    _tagged("FlowLog", "pass-flow-log", {maxAggregationInterval = 60, trafficType = "ALL", logDestinationType = "cloud-watch-logs"})
])

items = [_liveShape] + _listedIpv6 + _canonical + [_associations] + _explicitFalse + _strings + _attachments + _planningCidr + [_exactListed, _exactLayout, _exactPlanning, _stamped] + _mapPublicIp + [_passThrough]

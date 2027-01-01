import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# =============================================================================
# Network shapes beyond the defaults: each is what a person states for a new
# network and what an observe-only import states for an existing one.
#
# In assertResources a key in parentheses is evaluated as a JMESPath expression
# against the rendered resource; these tests use that to assert absence.
# =============================================================================

_ec2 = "ec2.aws.m.upbound.io/v1beta1"
_observe = ["Observe"]

_test = lambda name: str, spec: any, observed: [any], assertions: [any] -> any {
    metav1alpha1.CompositionTest {
        metadata.name = name
        spec = {
            compositionPath = "apis/networks/composition.yaml"
            xrdPath = "apis/networks/definition.yaml"
            timeoutSeconds = 120
            validate = True
            xr = {
                apiVersion = "aws.hops.ops.com.ai/v1alpha1"
                kind = "Network"
                metadata = {name = "net", namespace = "default"}
                spec = {region = "us-east-2", vpc.cidr = "10.0.0.0/16"} | spec
            }
            observedResources = observed
            assertResources = assertions
        }
    }
}

_mr = lambda kind: str, name: str, forProvider: any -> any {
    {apiVersion = _ec2, kind = kind, metadata.name = name, spec.forProvider = forProvider}
}

_imported = lambda kind: str, name: str, externalName: str, forProvider: any -> any {
    _mr(kind, name, forProvider) | {metadata.annotations = {"crossplane.io/external-name" = externalName}, spec.managementPolicies = _observe}
}

# What the Network reports to have composed: exact counts per kind.
_composed = lambda counts: {str:int} -> any {
    {
        apiVersion = "aws.hops.ops.com.ai/v1alpha1"
        kind = "Network"
        metadata.name = "net"
    } | {"(length(spec.crossplane.resourceRefs[?kind == '${kind}']))" = count for kind, count in counts}
}

# An observed resource. Not Ready: rendering must depend on the ID alone.
_observed = lambda kind: str, name: str, resourceName: str, id: str, forProvider: any -> any {
    {
        apiVersion = _ec2
        kind = kind
        metadata = {name = name, namespace = "default", annotations = {"crossplane.io/composition-resource-name" = resourceName}}
        spec.forProvider = forProvider
        status = {conditions = [{type = "Ready", status = "False"}], atProvider.id = id}
    }
}

_absent = lambda field: str -> any {
    {"(contains(keys(@), '${field}'))" = False}
}

# -----------------------------------------------------------------------------
# subnets[].routeTable
# -----------------------------------------------------------------------------
_pub = lambda az: str, cidr: str -> any {
    {name = "pub-" + az, availabilityZone = az, cidr = cidr, public = True}
}
_table = lambda subnet: str, table: str -> any {
    _mr("RouteTableAssociation", subnet + "-rta", {subnetIdRef.name = subnet, routeTableIdRef.name = table})
}

_routeTables = [
    # Two zones on one table, a third subnet on its own; the default name for the rest.
    _test("route-table-shared-across-zones", {
        managementPolicies = _observe
        subnets = [
            _pub("a", "10.0.0.0/24")
            {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20", routeTable = "app"}
            {name = "app-b", availabilityZone = "b", cidr = "10.0.32.0/20", routeTable = "app"}
            {name = "db-a", availabilityZone = "a", cidr = "10.0.48.0/24", routeTable = "db"}
            {name = "rest-b", availabilityZone = "b", cidr = "10.0.49.0/24"}
        ]
        nat.enabled = True
        routeTables = {
            externalNames = {public = "rtb-0pub", "private-app" = "rtb-0app", "private-db" = "rtb-0db", "private-b" = "rtb-0b"}
            forProvider = {"private-app" = {tags.Name = "app"}}
        }
    }, [], [
        _imported("RouteTable", "net-public", "rtb-0pub", {})
        _imported("RouteTable", "net-private-rt-app", "rtb-0app", {tags.Name = "app", "(length(keys(tags)))" = 1})
        _imported("RouteTable", "net-private-rt-db", "rtb-0db", {})
        _imported("RouteTable", "net-private-rt-b", "rtb-0b", {})
        _table("pub-a", "net-public")
        _table("app-a", "net-private-rt-app")
        _table("app-b", "net-private-rt-app")
        _table("db-a", "net-private-rt-db")
        _table("rest-b", "net-private-rt-b")
        _mr("Route", "net-rt-private-app-default-ipv4", {routeTableIdRef.name = "net-private-rt-app", natGatewayIdRef.name = "net-nat-a"})
        _mr("Route", "net-rt-private-db-default-ipv4", {routeTableIdRef.name = "net-private-rt-db", natGatewayIdRef.name = "net-nat-a"})
        _composed({RouteTable = 4, RouteTableAssociation = 5, Route = 4})
    ])
    # HighlyAvailable: a table named after a zone uses that zone's NAT gateway,
    # any other the gateway of the first listed subnet that names it.
    _test("route-table-highly-available-nat", {
        subnets = [
            _pub("a", "10.0.0.0/24")
            _pub("b", "10.0.1.0/24")
            {name = "one", availabilityZone = "a", cidr = "10.0.16.0/20", routeTable = "b"}
            {name = "two", availabilityZone = "b", cidr = "10.0.32.0/20", routeTable = "app"}
            {name = "three", availabilityZone = "a", cidr = "10.0.48.0/20", routeTable = "app"}
        ]
        nat = {enabled = True, strategy = "HighlyAvailable"}
    }, [], [
        _mr("Route", "net-rt-private-b-default-ipv4", {natGatewayIdRef.name = "net-nat-b"})
        _mr("Route", "net-rt-private-app-default-ipv4", {natGatewayIdRef.name = "net-nat-b"})
        _composed({RouteTable = 3, Route = 3})
    ])
    # Public subnets can name tables too; each gets the internet gateway routes.
    _test("route-table-public-keys", {
        vpc = {cidr = "10.0.0.0/16", ipv6.amazonProvided.enabled = True}
        subnets = [
            _pub("a", "10.0.0.0/24")
            _pub("b", "10.0.1.0/24") | {routeTable = "edge"}
        ]
        routeTables.externalNames = {"public-edge" = "rtb-0edge"}
    }, [], [
        _mr("RouteTable", "net-public-rt-edge", {vpcIdRef.name = "net"}) | {metadata.annotations = {"crossplane.io/external-name" = "rtb-0edge"}}
        _table("pub-a", "net-public")
        _table("pub-b", "net-public-rt-edge")
        _mr("Route", "net-public-default-ipv4", {routeTableIdRef.name = "net-public", gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-public-edge-default-ipv4", {routeTableIdRef.name = "net-public-rt-edge", destinationCidrBlock = "0.0.0.0/0", gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-public-edge-default-ipv6", {routeTableIdRef.name = "net-public-rt-edge", destinationIpv6CidrBlock = "::/0", gatewayIdRef.name = "net"})
        _composed({RouteTable = 2, Route = 4})
    ])
    # Every public subnet names a table: there is no shared one.
    _test("route-table-no-shared-public", {
        subnets = [_pub("a", "10.0.0.0/24") | {routeTable = "edge"}]
    }, [], [
        _table("pub-a", "net-public-rt-edge")
        _composed({RouteTable = 1, Route = 1})
    ])
    # A live subnet that moves: its association holds the old table's ID.
    _test("route-table-move-live-subnet", {
        subnets = [
            {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20", routeTable = "app"}
            {name = "app-b", availabilityZone = "b", cidr = "10.0.32.0/20", routeTable = "app"}
        ]
    }, [
        _observed("RouteTable", "net-private-rt-app", "rt-private-app", "rtb-0app", {})
        _observed("RouteTableAssociation", "app-a-rta", "rta-subnet-app-a", "rtbassoc-0a", {routeTableId = "rtb-0old", routeTableIdRef.name = "net-private-rt-a"})
        _observed("RouteTableAssociation", "app-b-rta", "rta-subnet-app-b", "rtbassoc-0b", {routeTableId = "rtb-0app", routeTableIdRef.name = "net-private-rt-app"})
    ], [
        _mr("RouteTableAssociation", "app-a-rta", {routeTableId = "rtb-0app", routeTableIdRef.name = "net-private-rt-app"})
        _mr("RouteTableAssociation", "app-b-rta", {routeTableIdRef.name = "net-private-rt-app"} | _absent("routeTableId"))
    ])
]

# -----------------------------------------------------------------------------
# routeTables.routes and routeTables.defaultRoutes
# -----------------------------------------------------------------------------
# One NAT gateway, an IPv6 block, a public table and the private tables a and db.
_routed = lambda name: str, routeTables: any, assertions: [any] -> any {
    _test(name, {
        vpc = {cidr = "10.0.0.0/16", ipv6.amazonProvided.enabled = True}
        subnets = [
            _pub("a", "10.0.0.0/24")
            {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
            {name = "db-a", availabilityZone = "a", cidr = "10.0.32.0/20", routeTable = "db"}
        ]
        nat.enabled = True
        routeTables = routeTables
    }, [], assertions)
}
_targets = {
    "10.1.0.0/16" = ["transitGatewayId", "tgw-0123"]
    "10.2.0.0/16" = ["vpcPeeringConnectionId", "pcx-0123"]
    "10.3.0.0/16" = ["vpcEndpointId", "vpce-0123"]
    "10.4.0.0/16" = ["networkInterfaceId", "eni-0123"]
    "10.5.0.0/16" = ["natGatewayId", "nat-0123"]
    "10.6.0.0/16" = ["gatewayId", "igw-0123"]
    "10.7.0.0/16" = ["gatewayId", "vgw-0123"]
    "10.8.0.0/16" = ["egressOnlyGatewayId", "eigw-0123"]
    "10.9.0.0/16" = ["localGatewayId", "lgw-0123"]
    "10.10.0.0/16" = ["carrierGatewayId", "cagw-0123"]
    "10.11.0.0/16" = ["coreNetworkArn", "arn:aws:networkmanager::123456789012:core-network/core-network-0123"]
    "10.12.0.0/16" = ["odbNetworkArn", "arn:aws:odb:us-east-2:123456789012:odb-network/odbnet_0123"]
}

_routes = [
    # Each destination and target goes in its own field; the defaults stay.
    _test("routes-observe-only", {
        managementPolicies = _observe
        subnets = [_pub("a", "10.0.0.0/24"), {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20"}]
        nat.enabled = True
        routeTables = {
            externalNames = {public = "rtb-0pub", "private-a" = "rtb-0a"}
            routes = {
                public = [{destination = "10.1.0.0/16", target = "pcx-0123", externalName = "rtb-0pub_10.1.0.0/16"}]
                "private-a" = [
                    {destination = "10.1.0.0/16", target = "tgw-0123", externalName = "rtb-0a_10.1.0.0/16"}
                    {destination = "2600:1f16:def::/56", target = "tgw-0123", externalName = "rtb-0a_2600:1f16:def::/56"}
                    {destination = "pl-0123", target = "vpce-0123", externalName = "rtb-0a_pl-0123"}
                ]
            }
        }
    }, [], [
        _imported("Route", "net-public.10-1-0-0-16", "rtb-0pub_10.1.0.0/16", {routeTableIdRef.name = "net-public", destinationCidrBlock = "10.1.0.0/16", vpcPeeringConnectionId = "pcx-0123"})
        _imported("Route", "net-rt-private-a.10-1-0-0-16", "rtb-0a_10.1.0.0/16", {routeTableIdRef.name = "net-private-rt-a", destinationCidrBlock = "10.1.0.0/16", transitGatewayId = "tgw-0123"})
        _imported("Route", "net-rt-private-a.2600-1f16-def--56", "rtb-0a_2600:1f16:def::/56", {destinationIpv6CidrBlock = "2600:1f16:def::/56", transitGatewayId = "tgw-0123"} | _absent("destinationCidrBlock"))
        _imported("Route", "net-rt-private-a.pl-0123", "rtb-0a_pl-0123", {destinationPrefixListId = "pl-0123", vpcEndpointId = "vpce-0123"} | _absent("destinationCidrBlock"))
        _mr("Route", "net-public-default-ipv4", {gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-a-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _composed({Route = 6})
    ])
    # Region, route table, destination and exactly one target.
    _routed("routes-every-target", {routes = {"private-db" = [{destination = d, target = t[1]} for d, t in _targets]}}, [
        _mr("Route", "net-rt-private-db." + d.replace(".", "-").replace("/", "-"), {"${t[0]}" = t[1], "(length(keys(@)))" = 4}) for d, t in _targets
    ] + [_composed({Route = 18})])
    # A stated default destination replaces the Network's own, in that table only.
    _routed("routes-replace-default", {routes = {
        public = [{destination = "::/0", target = "vpce-0123"}]
        "private-db" = [{destination = "0.0.0.0/0", target = "tgw-0123"}]
    }}, [
        _mr("Route", "net-public.0", {destinationIpv6CidrBlock = "::/0", vpcEndpointId = "vpce-0123"})
        _mr("Route", "net-public-default-ipv4", {gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-db.0-0-0-0-0", {destinationCidrBlock = "0.0.0.0/0", transitGatewayId = "tgw-0123"})
        _mr("Route", "net-rt-private-db-default-ipv6", {egressOnlyGatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-a-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _mr("Route", "net-rt-private-a-default-ipv6", {egressOnlyGatewayIdRef.name = "net"})
        _composed({Route = 6})
    ])
    # A table without default routes; an explicit true is the default.
    _routed("routes-no-defaults", {defaultRoutes = {"private-db" = False, "private-a" = True}, routes = {"private-db" = [{destination = "10.1.0.0/16", target = "tgw-0123"}]}}, [
        _mr("Route", "net-rt-private-db.10-1-0-0-16", {transitGatewayId = "tgw-0123"})
        _mr("Route", "net-rt-private-a-default-ipv4", {})
        _mr("Route", "net-rt-private-a-default-ipv6", {})
        _composed({Route = 5})
    ])
    # A target that is a reference, for a resource without an ID yet.
    _routed("routes-target-by-reference", {routes = {"private-a" = [{destination = "10.1.0.0/16", forProvider.networkInterfaceIdRef.name = "appliance"}]}}, [
        _mr("Route", "net-rt-private-a.10-1-0-0-16", {destinationCidrBlock = "10.1.0.0/16", networkInterfaceIdRef.name = "appliance", "(length(keys(@)))" = 4})
    ])
]

# -----------------------------------------------------------------------------
# additionalFlowLogs[] and the Firehose destination
# -----------------------------------------------------------------------------
_role = "arn:aws:iam::123456789012:role/flow"
_bucket = "arn:aws:s3:::flow"
_group = "arn:aws:logs:us-east-2:123456789012:log-group:flow"
_stream = "arn:aws:firehose:us-east-2:123456789012:deliverystream/flow"

_flowLogs = [
    _test("flow-logs-observe-only", {
        managementPolicies = _observe
        flowLogs = {enabled = True, externalName = "fl-0first", config = {destination = "s3", logDestinationArn = _bucket}}
        additionalFlowLogs = [
            {name = "rejected", externalName = "fl-0rejected", config = {logDestinationArn = _group, iamRoleArn = _role, trafficType = "REJECT"}, forProvider = {maxAggregationInterval = 60, tags = {}}}
            {name = "stream", externalName = "fl-0stream", config = {destination = "kinesis-data-firehose", logDestinationArn = _stream}}
        ]
    }, [], [
        _imported("FlowLog", "net-flow-log", "fl-0first", {logDestinationType = "s3", logDestination = _bucket, trafficType = "ALL"})
        _imported("FlowLog", "net-flow-log-rejected", "fl-0rejected", {vpcIdRef.name = "net", logDestinationType = "cloud-watch-logs", logDestination = _group, iamRoleArn = _role, trafficType = "REJECT", maxAggregationInterval = 60, "(length(keys(tags)))" = 0})
        _imported("FlowLog", "net-flow-log-stream", "fl-0stream", {logDestinationType = "kinesis-data-firehose", logDestination = _stream, trafficType = "ALL", tags.Name = "net-flow-log-stream"} | _absent("iamRoleArn"))
        _composed({FlowLog = 3})
    ])
    # An additional flow log needs no first one, and has its own policies.
    _test("flow-logs-additional-only", {
        additionalFlowLogs = [{name = "audit", managementPolicies = _observe, config.logDestinationArn = _group}]
    }, [], [
        _mr("FlowLog", "net-flow-log-audit", {logDestinationType = "cloud-watch-logs"}) | {spec.managementPolicies = _observe}
        _composed({FlowLog = 1})
    ])
    # Cross-account Firehose delivery uses a role, S3 delivery never does.
    _test("flow-logs-firehose-with-role", {
        flowLogs = {enabled = True, config = {destination = "kinesis-data-firehose", logDestinationArn = _stream, iamRoleArn = _role}}
        additionalFlowLogs = [{name = "bucket", config = {destination = "s3", logDestinationArn = _bucket, iamRoleArn = _role}}]
    }, [], [
        _mr("FlowLog", "net-flow-log", {logDestinationType = "kinesis-data-firehose", logDestination = _stream, iamRoleArn = _role})
        _mr("FlowLog", "net-flow-log-bucket", {logDestinationType = "s3", logDestination = _bucket} | _absent("iamRoleArn"))
    ])
]

# -----------------------------------------------------------------------------
# vpc.secondaryCidrs[]
# -----------------------------------------------------------------------------
_network = lambda extra: any -> any {
    {apiVersion = "aws.hops.ops.com.ai/v1alpha1", kind = "Network", metadata.name = "net"} | extra
}
# One subnet in the primary range and three in 100.64.0.0/18: its first and last
# /24, and one just past its end.
_ranged = lambda name: str, observed: [any], subnetExtra: any, assertions: [any] -> any {
    _test(name, {
        vpc = {cidr = "10.0.0.0/16", secondaryCidrs = [{name = "pods", cidr = "100.64.0.0/18"}]}
        subnets = [
            {name = "nodes-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
            {name = "first-a", availabilityZone = "a", cidr = "100.64.0.0/24"}
            {name = "last-a", availabilityZone = "a", cidr = "100.64.63.0/24"} | subnetExtra
            {name = "past-a", availabilityZone = "a", cidr = "100.64.64.0/24"}
        ]
    }, observed, assertions)
}
# "id" is empty until AWS has associated the range.
_range = lambda id: str -> any {
    _observed("VPCIPv4CidrBlockAssociation", "net-cidr-pods", "vpc-cidr-pods", id, {})
}

_secondaryCidrs = [
    _test("secondary-cidrs-observe-only", {
        managementPolicies = _observe
        vpc = {cidr = "10.0.0.0/16", secondaryCidrs = [{name = "pods", cidr = "100.64.0.0/16", externalName = "vpc-cidr-assoc-0123"}]}
        subnets = [{name = "pods-a", externalName = "subnet-0123", availabilityZone = "a", cidr = "100.64.0.0/18"}]
    }, [], [
        _imported("VPCIPv4CidrBlockAssociation", "net-cidr-pods", "vpc-cidr-assoc-0123", {vpcIdRef.name = "net", cidrBlock = "100.64.0.0/16", "(length(keys(@)))" = 3})
        _imported("Subnet", "pods-a", "subnet-0123", {cidrBlock = "100.64.0.0/18"})
        _network({status.network.cidr.ipv4Secondary = [{name = "pods", id = "Pending", cidr = "100.64.0.0/16"}]})
    ])
    # Not associated yet: only the new subnets in the range wait.
    _ranged("secondary-cidrs-new-subnets-wait", [_range("")], {}, [
        _mr("Subnet", "nodes-a", {cidrBlock = "10.0.16.0/20"})
        _mr("Subnet", "past-a", {cidrBlock = "100.64.64.0/24"})
        _composed({Subnet = 2, VPCIPv4CidrBlockAssociation = 1})
    ])
    # Associated, though not Ready: the ID is what counts.
    _ranged("secondary-cidrs-id-releases-subnets", [_range("vpc-cidr-assoc-0123")], {}, [
        _mr("Subnet", "first-a", {cidrBlock = "100.64.0.0/24"})
        _mr("Subnet", "last-a", {cidrBlock = "100.64.63.0/24"})
        _composed({Subnet = 4, VPCIPv4CidrBlockAssociation = 1})
    ])
    # A subnet that exists is never left out, which would delete it: neither a
    # composed one, nor one with an external name.
    _ranged("secondary-cidrs-existing-subnets-stay", [
        _observed("Subnet", "first-a", "subnet-first-a", "subnet-0123", {})
    ], {externalName = "subnet-0456"}, [
        _mr("Subnet", "first-a", {cidrBlock = "100.64.0.0/24"})
        _mr("Subnet", "last-a", {cidrBlock = "100.64.63.0/24"})
        _composed({Subnet = 4, VPCIPv4CidrBlockAssociation = 1})
    ])
    # IPAM: the pool and size are rendered, the CIDR and what is in it observed.
    _test("secondary-cidrs-from-ipam", {
        vpc = {cidr = "10.0.0.0/16", managementPolicies = ["Observe", "Create"], secondaryCidrs = [{name = "pods", ipamPoolId = "ipam-pool-0123", netmaskLength = 20}]}
        subnets = [{name = "pods-a", availabilityZone = "a", cidr = "10.9.0.0/24"}]
    }, [_range("") | {status.atProvider.cidrBlock = "10.9.0.0/20"}], [
        _mr("VPCIPv4CidrBlockAssociation", "net-cidr-pods", {ipv4IpamPoolId = "ipam-pool-0123", ipv4NetmaskLength = 20} | _absent("cidrBlock")) | {spec.managementPolicies = ["Observe", "Create"]}
        _composed({Subnet = 0})
        _network({status.network.cidr.ipv4Secondary = [{name = "pods", id = "Pending", cidr = "10.9.0.0/20"}]})
    ])
    # Deletion order: subnet, then its range, then the VPC.
    _ranged("secondary-cidrs-usages", [
        o | {status.conditions = [{type = "Ready", status = "True"}]} for o in [
            _observed("VPC", "net", "vpc", "vpc-0123", {})
            _range("vpc-cidr-assoc-0123")
            _observed("Subnet", "first-a", "subnet-first-a", "subnet-0123", {})
            _observed("Subnet", "nodes-a", "subnet-nodes-a", "subnet-0456", {})
        ]
    ], {}, [
        {apiVersion = "protection.crossplane.io/v1beta1", kind = "Usage", metadata.name = "net-delete-vpc-cidr-pods-before-vpc", spec = {of.kind = "VPC", by = {kind = "VPCIPv4CidrBlockAssociation", resourceRef.name = "net-cidr-pods"}}}
        {apiVersion = "protection.crossplane.io/v1beta1", kind = "Usage", metadata.name = "net-delete-subnet-first-a-before-vpc-cidr-pods", spec = {of = {kind = "VPCIPv4CidrBlockAssociation", resourceRef.name = "net-cidr-pods"}, by = {kind = "Subnet", resourceRef.name = "first-a"}}}
        _composed({Usage = 4})
    ])
]

# -----------------------------------------------------------------------------
# vpcEndpoints[]
# -----------------------------------------------------------------------------
_s3 = "com.amazonaws.us-east-2.s3"
_ecr = "com.amazonaws.us-east-2.ecr.api"
_twoZones = [
    {name = "app-a", externalName = "subnet-0a", availabilityZone = "a", cidr = "10.0.16.0/20"}
    {name = "app-b", externalName = "subnet-0b", availabilityZone = "b", cidr = "10.0.32.0/20"}
]
_ready = lambda resources: [any] -> any {
    [r | {status.conditions = [{type = "Ready", status = "True"}]} for r in resources]
}

_vpcEndpoints = [
    _test("vpc-endpoints-observe-only", {
        managementPolicies = _observe
        subnets = _twoZones
        routeTables.externalNames = {"private-a" = "rtb-0a", "private-b" = "rtb-0b"}
        vpcEndpoints = [
            {name = "s3", serviceName = _s3, externalName = "vpce-0s3", routeTables = ["private-a", "private-b"], forProvider.tags = {Name = "s3"}}
            {name = "ecr", type = "Interface", serviceName = _ecr, externalName = "vpce-0ecr", subnets = ["app-a", "app-b"], securityGroupIds = ["sg-0123"], privateDnsEnabled = True, forProvider.ipAddressType = "ipv4"}
        ]
    }, [], [
        _imported("VPCEndpoint", "net-endpoint-s3", "vpce-0s3", {vpcIdRef.name = "net", vpcEndpointType = "Gateway", serviceName = _s3, tags.Name = "s3", "(length(keys(tags)))" = 1} | _absent("privateDnsEnabled"))
        _imported("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-a", "vpce-0s3/rtb-0a", {vpcEndpointIdRef.name = "net-endpoint-s3", routeTableIdRef.name = "net-private-rt-a"})
        _imported("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-b", "vpce-0s3/rtb-0b", {vpcEndpointIdRef.name = "net-endpoint-s3", routeTableIdRef.name = "net-private-rt-b"})
        _imported("VPCEndpoint", "net-endpoint-ecr", "vpce-0ecr", {vpcEndpointType = "Interface", serviceName = _ecr, privateDnsEnabled = True, ipAddressType = "ipv4", tags.Name = "net-endpoint-ecr"})
        _imported("VPCEndpointSubnetAssociation", "net-endpoint-ecr.app-a", "vpce-0ecr/subnet-0a", {vpcEndpointIdRef.name = "net-endpoint-ecr", subnetIdRef.name = "app-a"})
        _imported("VPCEndpointSubnetAssociation", "net-endpoint-ecr.app-b", "vpce-0ecr/subnet-0b", {subnetIdRef.name = "app-b"})
        _imported("VPCEndpointSecurityGroupAssociation", "net-endpoint-ecr.sg-0123", "vpce-0ecr/sg-0123", {vpcEndpointIdRef.name = "net-endpoint-ecr", securityGroupId = "sg-0123", replaceDefaultAssociation = False})
        _composed({VPCEndpoint = 2, VPCEndpointRouteTableAssociation = 2, VPCEndpointSubnetAssociation = 2, VPCEndpointSecurityGroupAssociation = 1})
        _network({status.network.vpcEndpoints = [{name = "s3", id = "Pending"}, {name = "ecr", id = "Pending"}]})
    ])
    # A new network: no external names, layout subnets by "{tier}-{az}", an
    # explicit false kept, and the endpoint's policies on its associations.
    _test("vpc-endpoints-new-layout-network", {
        subnetLayout.availabilityZones = ["a", "b"]
        vpcEndpoints = [
            {name = "s3", serviceName = _s3, routeTables = ["public", "private-b"]}
            {name = "ecr", type = "Interface", serviceName = _ecr, subnets = ["private-a"], securityGroupIds = ["sg-0123"], privateDnsEnabled = False, managementPolicies = ["Observe", "Create"]}
        ]
    }, [], [
        _mr("VPCEndpointRouteTableAssociation", "net-endpoint-s3.public", {routeTableIdRef.name = "net-public"}) | {spec.managementPolicies = ["*"], "(contains(keys(metadata.annotations), 'crossplane.io/external-name'))" = False}
        _mr("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-b", {routeTableIdRef.name = "net-private-rt-b"})
        _mr("VPCEndpoint", "net-endpoint-ecr", {privateDnsEnabled = False}) | {spec.managementPolicies = ["Observe", "Create"]}
        _mr("VPCEndpointSubnetAssociation", "net-endpoint-ecr.private-a", {subnetIdRef.name = "net-private-a"}) | {spec.managementPolicies = ["Observe", "Create"]}
        _mr("VPCEndpointSecurityGroupAssociation", "net-endpoint-ecr.sg-0123", {securityGroupId = "sg-0123", replaceDefaultAssociation = False}) | {spec.managementPolicies = ["Observe", "Create"], "(contains(keys(metadata.annotations), 'crossplane.io/external-name'))" = False}
        _composed({VPCEndpoint = 2, VPCEndpointRouteTableAssociation = 2, VPCEndpointSubnetAssociation = 1, VPCEndpointSecurityGroupAssociation = 1})
    ])
    # An association the provider created keeps the name the provider gave it.
    _test("vpc-endpoints-observed-association-name", {
        vpcEndpoints = [{name = "ecr", type = "Interface", serviceName = _ecr, externalName = "vpce-0ecr", securityGroupIds = ["sg-0123", "sg-0456"]}]
    }, [
        _observed("VPCEndpoint", "net-endpoint-ecr", "vpc-endpoint-ecr", "vpce-0ecr", {})
        _observed("VPCEndpointSecurityGroupAssociation", "net-endpoint-ecr.sg-0123", "vpc-endpoint-ecr.sg.sg-0123", "a-vpce-0ecr789", {}) | {metadata: {annotations: {"crossplane.io/external-name" = "a-vpce-0ecr789"}}}
    ], [
        {apiVersion = _ec2, kind = "VPCEndpointSecurityGroupAssociation", metadata = {name = "net-endpoint-ecr.sg-0123", annotations = {"crossplane.io/external-name" = "a-vpce-0ecr789"}}}
        {apiVersion = _ec2, kind = "VPCEndpointSecurityGroupAssociation", metadata = {name = "net-endpoint-ecr.sg-0456", annotations = {"crossplane.io/external-name" = "vpce-0ecr/sg-0456"}}}
        _network({status.network.vpcEndpoints = [{name = "ecr", id = "vpce-0ecr"}]})
    ])
    # Deletion order: association, then its table or subnet; endpoint, then VPC.
    _test("vpc-endpoints-usages", {
        subnets = _twoZones
        vpcEndpoints = [
            {name = "s3", serviceName = _s3, routeTables = ["private-a"]}
            {name = "ecr", type = "Interface", serviceName = _ecr, subnets = ["app-b"], securityGroupIds = ["sg-0123"]}
        ]
    }, _ready([
        _observed("VPC", "net", "vpc", "vpc-0123", {})
        _observed("RouteTable", "net-private-rt-a", "rt-private-a", "rtb-0a", {})
        _observed("Subnet", "app-b", "subnet-app-b", "subnet-0b", {})
        _observed("VPCEndpoint", "net-endpoint-s3", "vpc-endpoint-s3", "vpce-0s3", {})
        _observed("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-a", "vpc-endpoint-s3.rt.private-a", "a-1", {})
        _observed("VPCEndpointSubnetAssociation", "net-endpoint-ecr.app-b", "vpc-endpoint-ecr.subnet.app-b", "a-2", {})
        _observed("VPCEndpointSecurityGroupAssociation", "net-endpoint-ecr.sg-0123", "vpc-endpoint-ecr.sg.sg-0123", "a-3", {})
    ]), [
        {apiVersion = "protection.crossplane.io/v1beta1", kind = "Usage", metadata.name = "net-delete-vpc-endpoint-s3-before-vpc", spec = {of.kind = "VPC", by = {kind = "VPCEndpoint", resourceRef.name = "net-endpoint-s3"}}}
        {apiVersion = "protection.crossplane.io/v1beta1", kind = "Usage", metadata.name = "net-delete-vpc-endpoint-s3.rt.private-a-before-rt-private-a", spec = {of = {kind = "RouteTable", resourceRef.name = "net-private-rt-a"}, by = {kind = "VPCEndpointRouteTableAssociation", resourceRef.name = "net-endpoint-s3.private-a"}}}
        {apiVersion = "protection.crossplane.io/v1beta1", kind = "Usage", metadata.name = "net-delete-vpc-endpoint-ecr.subnet.app-b-before-subnet-app-b", spec = {of = {kind = "Subnet", resourceRef.name = "app-b"}, by = {kind = "VPCEndpointSubnetAssociation", resourceRef.name = "net-endpoint-ecr.app-b"}}}
        # Those three, the route table and the subnet before the VPC.
        _composed({Usage = 5})
    ])
]

# -----------------------------------------------------------------------------
# routeTables.additionalKeys
# -----------------------------------------------------------------------------
_additionalKeys = [
    # A VPC without subnets: a route table, and no association or route.
    _test("additional-route-table-alone", {
        managementPolicies = _observe
        subnetLayout = {public.enabled = False, private.enabled = False}
        routeTables = {
            additionalKeys = ["private-old"]
            externalNames = {"private-old" = "rtb-0old"}
            forProvider = {"private-old" = {tags = {}}}
        }
    }, [
        _observed("RouteTable", "net-private-rt-old", "rt-private-old", "rtb-0old", {})
    ], [
        _imported("RouteTable", "net-private-rt-old", "rtb-0old", {vpcIdRef.name = "net", "(length(keys(tags)))" = 0})
        _composed({VPC = 1, RouteTable = 1, RouteTableAssociation = 0, Route = 0, Subnet = 0})
        _network({status.network = {routeTables = {private = [{name = "net-private-rt-old", id = "rtb-0old", "(length(keys(@)))" = 2}]}, "(contains(keys(@), 'subnets'))" = False}})
    ])
    # Next to subnet tables, with NAT and IPv6: no default route, but for the
    # table that says so; the stated routes; the tables of the subnets as before.
    _test("additional-route-tables-routes", {
        vpc = {cidr = "10.0.0.0/16", ipv6.amazonProvided.enabled = True}
        subnets = [_pub("a", "10.0.0.0/24"), {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20"}]
        nat.enabled = True
        routeTables = {
            additionalKeys = ["private-old", "private-spare", "public-edge", "private-extra"]
            externalNames = {"private-spare" = "rtb-0spare"}
            routes = {"private-spare" = [
                {destination = "0.0.0.0/0", target = "tgw-0123", externalName = "rtb-0spare_0.0.0.0/0"}
                {destination = "10.1.0.0/16", target = "pcx-0123"}
            ]}
            defaultRoutes = {"private-extra" = True}
        }
    }, [], [
        _mr("RouteTable", "net-private-rt-old", {tags.Name = "net-private-rt-old"}) | {"(contains(keys(metadata.annotations), 'crossplane.io/external-name'))" = False}
        _mr("RouteTable", "net-public-rt-edge", {vpcIdRef.name = "net"}) | {metadata.labels = {"hops.ops.com.ai/tier" = "public"}}
        _mr("Route", "net-rt-private-spare.0-0-0-0-0", {routeTableIdRef.name = "net-private-rt-spare", destinationCidrBlock = "0.0.0.0/0", transitGatewayId = "tgw-0123"}) | {metadata.annotations = {"crossplane.io/external-name" = "rtb-0spare_0.0.0.0/0"}}
        _mr("Route", "net-rt-private-spare.10-1-0-0-16", {vpcPeeringConnectionId = "pcx-0123"})
        _mr("Route", "net-rt-private-extra-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _mr("Route", "net-rt-private-extra-default-ipv6", {egressOnlyGatewayIdRef.name = "net"})
        _table("pub-a", "net-public")
        _table("app-a", "net-private-rt-a")
        # Two defaults each for public, private-a and private-extra; two stated.
        _composed({RouteTable = 6, RouteTableAssociation = 2, Route = 8})
    ])
    # A gateway endpoint on a table no subnet uses.
    _test("additional-route-table-gateway-endpoint", {
        managementPolicies = _observe
        subnets = _twoZones
        routeTables = {
            additionalKeys = ["private-old"]
            externalNames = {"private-a" = "rtb-0a", "private-b" = "rtb-0b", "private-old" = "rtb-0old"}
        }
        vpcEndpoints = [{name = "s3", serviceName = _s3, externalName = "vpce-0s3", routeTables = ["private-a", "private-old"]}]
    }, [], [
        _imported("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-old", "vpce-0s3/rtb-0old", {routeTableIdRef.name = "net-private-rt-old"})
        _imported("VPCEndpointRouteTableAssociation", "net-endpoint-s3.private-a", "vpce-0s3/rtb-0a", {routeTableIdRef.name = "net-private-rt-a"})
        _composed({RouteTable = 3, VPCEndpointRouteTableAssociation = 2})
    ])
    # Listing a table that a subnet uses changes nothing: one table, its zone and
    # its default routes. "public" is listed without a public subnet.
    _test("additional-route-table-used-by-subnet", {
        subnets = [
            _pub("a", "10.0.0.0/24") | {routeTable = "edge"}
            {name = "app-b", availabilityZone = "b", cidr = "10.0.16.0/20", routeTable = "app"}
        ]
        nat.enabled = True
        routeTables.additionalKeys = ["private-app", "public-edge", "public"]
    }, [], [
        _mr("RouteTable", "net-private-rt-app", {}) | {metadata.labels = {"hops.ops.com.ai/az" = "b"}}
        _mr("RouteTable", "net-public", {})
        _mr("Route", "net-rt-private-app-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _mr("Route", "net-rt-public-edge-default-ipv4", {gatewayIdRef.name = "net"})
        _composed({RouteTable = 3, RouteTableAssociation = 2, Route = 2})
        _network({status.network.routeTables.private = [{name = "net-private-rt-app", availabilityZone = "us-east-2b"}]})
    ])
    # A layout's subnets are unknown while IPAM allocates the VPC's CIDR: the
    # listed table is there already, and a key of a later table is no error.
    _test("additional-route-table-before-layout-subnets", {
        ipam.ipv4 = {enabled = True, poolId = "ipam-pool-0123"}
        subnetLayout.availabilityZones = ["a", "b"]
        routeTables = {
            additionalKeys = ["private-spare"]
            routes = {"private-a" = [{destination = "10.1.0.0/16", target = "pcx-0123"}], "private-spare" = [{destination = "10.1.0.0/16", target = "pcx-0123"}]}
        }
    }, [], [
        _mr("Route", "net-rt-private-spare.10-1-0-0-16", {routeTableIdRef.name = "net-private-rt-spare"})
        _composed({RouteTable = 1, Route = 1, Subnet = 0})
    ])
]

# -----------------------------------------------------------------------------
# subnets[].ipv6.native
# -----------------------------------------------------------------------------
_v6 = lambda name: str, az: str, cidr: str -> any {
    {name = name, availabilityZone = az, ipv6 = {native = True, amazonProvidedCidr = cidr}}
}
_v6Network = {
    vpc = {cidr = "10.0.0.0/16", ipv6.amazonProvided.enabled = True}
    nat.enabled = True
}

_ipv6Only = [
    # Tables of their own: only ::/0, through the tier's gateway, and the stated
    # NAT64 route. The dual-stack subnets next to them are as before.
    _test("ipv6-only-subnets-observe-only", _v6Network | {
        managementPolicies = _observe
        subnets = [
            _pub("a", "10.0.0.0/24") | {ipv6.amazonProvidedCidr = "2600:1f16:abc::/64"}
            _v6("edge-a", "a", "2600:1f16:abc:1::/64") | {public = True, routeTable = "edge", externalName = "subnet-0edge"}
            {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20", ipv6.amazonProvidedCidr = "2600:1f16:abc:2::/64"}
            _v6("pods-a", "a", "2600:1f16:abc:3::/64") | {ipv6.assignAddressOnCreation = False, routeTable = "pods", externalName = "subnet-0pods", forProvider = {enableDns64 = True, tags = {}}}
        ]
        routeTables = {
            externalNames = {"public-edge" = "rtb-0edge", "private-pods" = "rtb-0pods"}
            associationExternalNames = {"pods-a" = "rtbassoc-0pods"}
            routes = {"private-pods" = [{destination = "64:ff9b::/96", target = "nat-0123"}]}
        }
    }, [], [
        _imported("Subnet", "edge-a", "subnet-0edge", {
            ipv6Native = True
            ipv6CidrBlock = "2600:1f16:abc:1::/64"
            assignIpv6AddressOnCreation = True
            mapPublicIpOnLaunch = False
            tags = {"hops.ops.com.ai/tier" = "public"}
        } | _absent("cidrBlock"))
        _imported("Subnet", "pods-a", "subnet-0pods", {
            ipv6Native = True
            ipv6CidrBlock = "2600:1f16:abc:3::/64"
            assignIpv6AddressOnCreation = False
            enableDns64 = True
            mapPublicIpOnLaunch = False
            "(length(keys(tags)))" = 0
        } | _absent("cidrBlock"))
        _mr("Subnet", "pub-a", {cidrBlock = "10.0.0.0/24", mapPublicIpOnLaunch = True} | _absent("ipv6Native"))
        _mr("Subnet", "app-a", {cidrBlock = "10.0.16.0/20", ipv6CidrBlock = "2600:1f16:abc:2::/64"} | _absent("ipv6Native"))
        _table("edge-a", "net-public-rt-edge")
        _imported("RouteTableAssociation", "pods-a-rta", "rtbassoc-0pods", {routeTableIdRef.name = "net-private-rt-pods"})
        _mr("Route", "net-rt-public-edge-default-ipv6", {destinationIpv6CidrBlock = "::/0", gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-pods-default-ipv6", {destinationIpv6CidrBlock = "::/0", egressOnlyGatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-pods.64-ff9b--96", {destinationIpv6CidrBlock = "64:ff9b::/96", natGatewayId = "nat-0123"})
        # Two defaults each for public and private-a, one each for the IPv6-only tables, one stated.
        _composed({Subnet = 4, RouteTable = 4, RouteTableAssociation = 4, Route = 7, NATGateway = 1})
        _network({status.network.subnets = {
            public = [{name = "pub-a", ipv4CidrBlock = "Pending"}, {name = "edge-a", "(contains(keys(@), 'ipv4CidrBlock'))" = False}]
            private = [{name = "app-a", ipv4CidrBlock = "Pending"}, {name = "pods-a", id = "Pending", ipv6CidrBlock = "Pending", "(contains(keys(@), 'ipv4CidrBlock'))" = False}]
        }})
    ])
    # A table keeps its IPv4 default for the subnet with an IPv4 range that is
    # also on it, or when defaultRoutes says so; being listed in additionalKeys
    # does not add one. The NAT gateway and the transit gateway attachment pass
    # over the IPv6-only subnet listed first.
    _test("ipv6-only-subnets-among-others", _v6Network | {
        subnets = [
            _v6("edge-a", "a", "2600:1f16:abc:1::/64") | {public = True}
            _pub("a", "10.0.0.0/24")
            _v6("pods-a", "a", "2600:1f16:abc:3::/64")
            {name = "app-a", availabilityZone = "a", cidr = "10.0.16.0/20"}
            _v6("pods-b", "b", "2600:1f16:abc:4::/64")
            _v6("pods-c", "c", "2600:1f16:abc:5::/64")
        ]
        routeTables = {additionalKeys = ["private-b"], defaultRoutes = {"private-c" = True}}
        transitGateway = {enabled = True, config.tgwId = "tgw-0123"}
    }, _ready([_observed("VPC", "net", "vpc", "vpc-0123", {})]), [
        _table("pods-a", "net-private-rt-a")
        _table("app-a", "net-private-rt-a")
        _mr("Route", "net-public-default-ipv4", {gatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-a-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _mr("Route", "net-rt-private-b-default-ipv6", {egressOnlyGatewayIdRef.name = "net"})
        _mr("Route", "net-rt-private-c-default-ipv4", {natGatewayIdRef.name = "net-nat-a"})
        _mr("NATGateway", "net-nat-a", {subnetIdRef.name = "pub-a"})
        _mr("TransitGatewayVPCAttachment", "net-tgw-attachment", {"(length(subnetIdRefs))" = 1, subnetIdRefs = [{name = "app-a"}]})
        # Two defaults for each of the four tables, less private-b's IPv4 one.
        _composed({Subnet = 6, RouteTable = 4, Route = 7, NATGateway = 1})
    ])
]

items = _routeTables + _routes + _flowLogs + _secondaryCidrs + _vpcEndpoints + _additionalKeys + _ipv6Only

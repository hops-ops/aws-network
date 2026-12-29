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
items = _listedIpv6 + _canonical

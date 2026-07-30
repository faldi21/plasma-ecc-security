// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/**
 * @title NguyenAccumulator
 * @dev Pairing-based (bilinear) cryptographic accumulator over BN254
 * (alt_bn128), following the Nguyen (2005) / Camenisch-Lysyanskaya
 * construction. Jalur B of Paper 2 — see docs/paper2-security-qa.md Q4.
 *
 *   A          = g1^(prod(x_i + s))            — O(1) commitment, public
 *   witness_j  = g1^(prod_{i != j}(x_i + s))    — O(1) proof, public
 *
 * where `s` is a secret trapdoor scalar known ONLY to the operator backend
 * (chosen once, never published). Soundness rests on the q-Strong
 * Diffie-Hellman assumption: without knowing `s`, an attacker cannot compute
 * a valid witness for an element that was never actually accumulated —
 * unlike the additive accumulator in ECCAccumulator.sol, where anyone can
 * compute witness' = A - e'*G for ANY e' (no secret involved at all).
 *
 * Verification equation (standard form):
 *   e(witness_j, (s + x_j)*G2) == e(A, G2)
 *
 * Rearranged to avoid needing G2 scalar multiplication or point addition
 * on-chain (neither has an EVM precompile — only G1 add/mul do, at 0x06/0x07,
 * plus the pairing check itself at 0x08), by pushing the dynamic (per-call)
 * scalar `x_j` onto the G1 side via bilinearity:
 *   e(w, (s+x)G2) = e(w, sG2) * e(w, xG2) = e(w, sG2) * e(x*w, G2)
 *   => e(w, sG2) * e(x*w, G2) * e(-A, G2) == 1
 *   => e(w, sG2) * e(x*w - A, G2) == 1
 *
 * so only `srsG2S = s*G2` (a fixed public parameter, safe to publish — it
 * reveals nothing about `s` under the discrete log assumption) and the fixed
 * G2 generator are ever used on the G2 side; everything dynamic is G1
 * arithmetic via precompiles.
 *
 * G2 point encoding note: the EVM's ecPairing precompile (0x08) expects each
 * G2 coordinate as (imaginary coefficient, real part) — i.e. (c1, c0), NOT
 * (c0, c1). This was verified empirically against a live EVM (not just taken
 * from spec/memory): feeding the G2 generator in (c1,c0,c1,c0) order into
 * 0x08 for e(G1,G2)*e(-G1,G2) returns 1 (correct); (c0,c1,c0,c1) order causes
 * the precompile to revert (invalid point — confirms the coordinate order,
 * since a naive swap of a valid point is essentially never itself on-curve).
 */
library NguyenAccumulator {
    // BN254 (alt_bn128) base field modulus (for G1 y-coordinate negation).
    uint256 internal constant FIELD_MODULUS =
        21888242871839275222246405745257275088696311157297823662689037894645226208583;

    struct G1Point {
        uint256 x;
        uint256 y;
    }

    /// @dev Field element ordering is (x1, x0, y1, y0) = (Xc1, Xc0, Yc1, Yc0) —
    /// see the G2 encoding note above. This is the exact calldata layout the
    /// ecPairing precompile expects, so no reordering is needed at call time.
    struct G2Point {
        uint256 x1;
        uint256 x0;
        uint256 y1;
        uint256 y0;
    }

    function g1Generator() internal pure returns (G1Point memory) {
        return G1Point(1, 2);
    }

    function g2Generator() internal pure returns (G2Point memory) {
        return G2Point(
            11559732032986387107991004021392285783925812861821192530917403151452391805634,
            10857046999023057135944570762232829481370756359578518086990519993285655852781,
            4082367875863433681332203403145435568316851327593401208105741076214120093531,
            8495653923123431417604973247489272438418190587263600148770280649306958101930
        );
    }

    /// @dev G1 point addition via the EVM precompile at 0x06.
    function g1Add(G1Point memory a, G1Point memory b) internal view returns (G1Point memory r) {
        uint256[4] memory input = [a.x, a.y, b.x, b.y];
        bool success;
        assembly {
            success := staticcall(gas(), 0x06, input, 0x80, r, 0x40)
        }
        require(success, "NguyenAccumulator: ecAdd failed");
    }

    /// @dev G1 scalar multiplication via the EVM precompile at 0x07. Any
    /// uint256 scalar is valid input (n*P == (n mod groupOrder)*P by group
    /// periodicity), so `scalar` need not be pre-reduced by the caller.
    function g1ScalarMul(G1Point memory p, uint256 scalar) internal view returns (G1Point memory r) {
        uint256[3] memory input = [p.x, p.y, scalar];
        bool success;
        assembly {
            success := staticcall(gas(), 0x07, input, 0x60, r, 0x40)
        }
        require(success, "NguyenAccumulator: ecMul failed");
    }

    /// @dev Additive inverse of a G1 point (negate y mod FIELD_MODULUS).
    function g1Negate(G1Point memory p) internal pure returns (G1Point memory) {
        if (p.x == 0 && p.y == 0) return p;
        return G1Point(p.x, FIELD_MODULUS - (p.y % FIELD_MODULUS));
    }

    /// @dev Two-pair pairing check via the EVM precompile at 0x08: returns
    /// true iff e(a1,a2) * e(b1,b2) == 1 in GT.
    function pairing2(
        G1Point memory a1,
        G2Point memory a2,
        G1Point memory b1,
        G2Point memory b2
    ) internal view returns (bool result) {
        uint256[12] memory input = [
            a1.x, a1.y, a2.x1, a2.x0, a2.y1, a2.y0,
            b1.x, b1.y, b2.x1, b2.x0, b2.y1, b2.y0
        ];
        uint256[1] memory out;
        bool success;
        assembly {
            success := staticcall(gas(), 0x08, input, 0x180, out, 0x20)
        }
        require(success, "NguyenAccumulator: ecPairing failed");
        result = out[0] == 1;
    }

    /**
     * @dev Verifies that `element` is a member of the accumulator committed
     * as `accumulatorValue`, given `witness` and the public setup parameter
     * `srsG2S = s*G2` (safe to store on-chain — see file-level docs).
     *
     * Checks: e(witness, srsG2S) * e(element*witness - accumulatorValue, G2) == 1
     */
    function verifyMembership(
        G1Point memory witness,
        uint256 element,
        G1Point memory accumulatorValue,
        G2Point memory srsG2S
    ) internal view returns (bool) {
        G1Point memory scaled = g1ScalarMul(witness, element);
        G1Point memory lhs2 = g1Add(scaled, g1Negate(accumulatorValue));
        return pairing2(witness, srsG2S, lhs2, g2Generator());
    }
}

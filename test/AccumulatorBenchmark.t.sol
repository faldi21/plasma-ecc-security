// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/libraries/ECCAccumulator.sol";
import "../src/libraries/NguyenAccumulator.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/**
 * @title AccumulatorBenchmarkTest
 * @dev Paper 2 data: gas + proof-size comparison across all three exit-gate
 * strategies discussed in docs/paper2-security-qa.md —
 *   ECC (Paper 1 baseline, vacuous/unsound)
 *   Merkle (Jalur A, sound, O(log n) proof)
 *   Nguyen pairing accumulator (Jalur B, sound, O(1) proof)
 *
 * Deliberately self-contained (no live Anvil deployment, no cross-branch
 * checkout) — ECCAccumulator.sol, NguyenAccumulator.sol, and OZ's
 * MerkleProof are all available as libraries directly on this branch, so
 * their verification cost can be measured in isolation via plain Foundry
 * tests. Each test does ONLY the verify call under measurement; all inputs
 * are precomputed in setUp() so the reported "(gas: N)" for each test is
 * (call overhead +) the verification cost itself, matching the isolation
 * methodology already used for Paper 1 in VerifyGasMeasurement.ts.
 *
 * Reproduce with: forge test --match-path test/AccumulatorBenchmark.t.sol -vv
 * The final test (testPrintSummaryTable) logs a markdown-ready table; its
 * own reported gas number is irrelevant (it's just console.log calls).
 */
contract AccumulatorBenchmarkTest is Test {
    // ============ ECC (vacuous) ============
    ECCAccumulator.Point eccWitness;
    ECCAccumulator.Point eccAccumulatorValue;
    bytes32 constant ECC_ELEMENT = keccak256("ecc-element");

    // ============ Merkle (Jalur A) — set sizes matching Paper 1's Table 2 ============
    uint256[4] MERKLE_SET_SIZES = [uint256(10), 100, 500, 1000];
    mapping(uint256 => bytes32) merkleRootOf;      // setSize => root
    mapping(uint256 => bytes32[]) merkleProofOf;   // setSize => proof for leaf 0
    bytes32 constant MERKLE_TARGET_LEAF_TAG = "leaf-0-tag"; // unused, kept for clarity

    // ============ Nguyen (Jalur B) ============
    NguyenAccumulator.G1Point nguyenWitness;
    NguyenAccumulator.G1Point nguyenAccumulatorValue;
    NguyenAccumulator.G2Point nguyenSrsG2S;
    uint256 constant NGUYEN_ELEMENT = 111;

    function setUp() public {
        // --- ECC: honest (witness=G, accumulatorValue=G+e*G), matches
        // production ECCAccumulator.initialize()+add() semantics.
        ECCAccumulator.Point memory g = ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );
        eccWitness = g;
        eccAccumulatorValue = _eccPointAdd(g, _eccScalarMul(g, uint256(ECC_ELEMENT)));

        // --- Merkle: build a real tree per set size, proof for leaf index 0.
        for (uint256 i = 0; i < MERKLE_SET_SIZES.length; i++) {
            uint256 n = MERKLE_SET_SIZES[i];
            (bytes32 root, bytes32[] memory proof) = _buildMerkleTreeAndProof(n, 0);
            merkleRootOf[n] = root;
            merkleProofOf[n] = proof;
        }

        // --- Nguyen: 2-element honest vectors (s=12345, e1=111, e2=222),
        // same vectors as test/NguyenAccumulator.t.sol (computed via the
        // noble-curves bn254 module — see that file's header for the script).
        nguyenWitness = NguyenAccumulator.G1Point(
            2124246320632848971931231132521984816779623604554574779824955816684011797306,
            8872275262685961199084114338095138698695265443727990815096397300924129534732
        );
        nguyenAccumulatorValue = NguyenAccumulator.G1Point(
            7936826069655582996308443744151338855164258781842825219421338878301638197646,
            2174398139397231864086606674887927130192421374174480802169821945010290360485
        );
        nguyenSrsG2S = NguyenAccumulator.G2Point(
            448602512351820053537578350330943944299093775480635140124264317645075730570,
            3192987715530305580946656034371093193867421631544099513284129268236929013789,
            3049665309719187264176258658325297011616596223981498538539541783749822515442,
            13584593069657188777564781531889207910929617773138379471284502551228322987148
        );
    }

    // ============ Gas benchmarks ============

    function testGas_ECCVerify() public view {
        bool ok = ECCAccumulator.verifyWithAccumulator(ECC_ELEMENT, eccWitness, eccAccumulatorValue);
        assertTrue(ok);
    }

    function testGas_MerkleVerify_N10() public view {
        assertTrue(MerkleProof.verify(merkleProofOf[10], merkleRootOf[10], _leaf(0)));
    }

    function testGas_MerkleVerify_N100() public view {
        assertTrue(MerkleProof.verify(merkleProofOf[100], merkleRootOf[100], _leaf(0)));
    }

    function testGas_MerkleVerify_N500() public view {
        assertTrue(MerkleProof.verify(merkleProofOf[500], merkleRootOf[500], _leaf(0)));
    }

    function testGas_MerkleVerify_N1000() public view {
        assertTrue(MerkleProof.verify(merkleProofOf[1000], merkleRootOf[1000], _leaf(0)));
    }

    function testGas_NguyenVerify() public view {
        bool ok = NguyenAccumulator.verifyMembership(nguyenWitness, NGUYEN_ELEMENT, nguyenAccumulatorValue, nguyenSrsG2S);
        assertTrue(ok);
    }

    // ============ Proof-size summary (structural, no chain calls needed) ============

    function testPrintSummaryTable() public view {
        console2.log("=== Jalur A/B benchmark: proof size (bytes) ===");
        console2.log("ECC (Paper 1, vacuous):    64 (constant, O(1)) -- UNSOUND");
        for (uint256 i = 0; i < MERKLE_SET_SIZES.length; i++) {
            uint256 n = MERKLE_SET_SIZES[i];
            console2.log("Merkle (Jalur A) n=%s: proofLen=%s bytes=%s", n, merkleProofOf[n].length, merkleProofOf[n].length * 32);
        }
        console2.log("Nguyen (Jalur B):          64 (constant, O(1)) -- SOUND");
        console2.log("");
        console2.log("Run with -vv and see [PASS] ... (gas: N) lines above for gas cost per scheme.");
    }

    // ============ Helpers ============

    function _leaf(uint256 i) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("leaf", i));
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    /// @dev Builds an n-leaf tree (leaves = keccak256("leaf", i)) using the
    /// same odd-node-carried-up convention as MerkleTreeService.ts, and
    /// returns (root, proof for leaf at `targetIndex`).
    function _buildMerkleTreeAndProof(uint256 n, uint256 targetIndex)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proof)
    {
        bytes32[] memory layer = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) {
            layer[i] = _leaf(i);
        }

        bytes32[] memory tempProof = new bytes32[](64);
        uint256 proofLen = 0;
        uint256 index = targetIndex;

        while (layer.length > 1) {
            uint256 nextLen = (layer.length + 1) / 2;
            bytes32[] memory next = new bytes32[](nextLen);
            for (uint256 i = 0; i < layer.length; i += 2) {
                if (i + 1 < layer.length) {
                    next[i / 2] = _hashPair(layer[i], layer[i + 1]);
                } else {
                    next[i / 2] = layer[i];
                }
            }

            uint256 siblingIndex = index % 2 == 1 ? index - 1 : index + 1;
            if (siblingIndex < layer.length) {
                tempProof[proofLen] = layer[siblingIndex];
                proofLen++;
            }

            index = index / 2;
            layer = next;
        }

        root = layer[0];
        proof = new bytes32[](proofLen);
        for (uint256 i = 0; i < proofLen; i++) {
            proof[i] = tempProof[i];
        }
    }

    function _eccScalarMul(ECCAccumulator.Point memory p, uint256 scalar) internal view returns (ECCAccumulator.Point memory) {
        return ECCAccumulator.scalarMul(p, scalar);
    }

    function _eccPointAdd(ECCAccumulator.Point memory a, ECCAccumulator.Point memory b) internal view returns (ECCAccumulator.Point memory) {
        return ECCAccumulator.pointAdd(a, b);
    }
}

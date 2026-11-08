// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXO.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/ECCAccumulator.sol";
import "./legacy/LegacyChallengeExitWithSpendProof.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/**
 * @title MerkleGateUnboundVsRepairedGasBenchmark
 * @dev TUGAS_REPO_R1_MERKLE_GAS.md — direct measurement of the four rows the
 * reviewer asked for, all with the same gasleft()-delta methodology and the
 * same tree-building helper, so n=10/n=1000 are comparable across rows:
 *
 *   1. challengeExitWithSpendProof on RootChainUTXOTrulyUnboundChallenge
 *      (test/legacy/LegacyChallengeExitWithSpendProof.sol) — the fully
 *      unbound, pre-c6e5a62 form (caller-supplied leaf, no derivation), with
 *      the additive ECC accumulator call OMITTED (already measured in
 *      isolation at 2,141,529 gas per the paper's §4.2/5.4, not repeated
 *      here).
 *   2. challengeExitWithSignedSpend on RootChainUTXO (production, repaired:
 *      derived leaf + ECDSA owner signature).
 *   3. MerkleProof.verify alone, against the exact same spend tree used for
 *      rows 1-2 (same leaf, same n).
 *   4. MessageHashUtils.toEthSignedMessageHash + ECDSA.recover alone, same
 *      signature as row 2 (n-independent).
 *
 * Reproduce with: forge test --match-path test/MerkleGateUnboundVsRepairedGasBenchmark.t.sol -vv
 */
contract MerkleGateUnboundVsRepairedGasBenchmark is Test {
    RootChainUTXOTrulyUnboundChallenge public unboundChain;
    RootChainUTXO public repairedChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xA11CE;
    address public user1;
    address public user2 = address(0x4);

    ECCAccumulator.Point internal G = ECCAccumulator.Point(
        0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
        0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
    );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        unboundChain = new RootChainUTXOTrulyUnboundChallenge(operator);
        repairedChain = new RootChainUTXO(operator, false);

        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    // ============ shared helpers (identical for every row) ============

    function _deposit(RootChainUTXO chain, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user1);
        token.approve(address(chain), amount);
        utxoId = chain.deposit(address(token), amount);
        vm.stopPrank();
    }

    function _honestAccumulatorAndWitness(bytes32 element)
        internal
        view
        returns (ECCAccumulator.Point memory accumulatorValue, ECCAccumulator.Point memory witness)
    {
        ECCAccumulator.Point memory eG = ECCAccumulator.scalarMul(G, uint256(element));
        accumulatorValue = ECCAccumulator.pointAdd(G, eG);
        witness = G;
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _filler(uint256 i) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("filler", i));
    }

    /// @dev Builds an n-leaf tree where leaf 0 = `target` and the rest are
    /// filler leaves, returns (root, proof for leaf 0). Same convention as
    /// SignedSpendChallengeGasBenchmark.t.sol / AccumulatorBenchmark.t.sol.
    function _buildTreeWithTargetAtZero(bytes32 target, uint256 n)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proof)
    {
        bytes32[] memory layer = new bytes32[](n);
        layer[0] = target;
        for (uint256 i = 1; i < n; i++) {
            layer[i] = _filler(i);
        }

        bytes32[] memory tempProof = new bytes32[](64);
        uint256 proofLen = 0;
        uint256 index = 0;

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

    function _startExitOn(RootChainUTXO chain, bytes32 utxoId)
        internal
        returns (bytes32 exitId, uint256 exitBlock)
    {
        bytes32 otherLeaf = keccak256("unrelated-deposit-leaf");
        bytes32 depositRoot = _hashPair(utxoId, otherLeaf);
        bytes32[] memory depositProof = new bytes32[](1);
        depositProof[0] = otherLeaf;
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        chain.submitBlock(accVal, depositRoot, 1);
        exitBlock = chain.currentPlasmaBlock();

        vm.prank(user1);
        chain.startExit(utxoId, exitBlock, witness, depositProof);
        exitId = keccak256(abi.encodePacked(user1, utxoId, exitBlock, block.timestamp));
    }

    function _signedSpendTx(bytes32 utxoId)
        internal
        view
        returns (
            bytes32[] memory inputs,
            address[] memory outputs,
            uint256[] memory amounts,
            uint256 nonce,
            bytes memory signature,
            bytes32 txHash
        )
    {
        inputs = new bytes32[](1);
        inputs[0] = utxoId;
        outputs = new address[](1);
        outputs[0] = user2;
        amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;
        nonce = 0;

        txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, nonce));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);
        signature = abi.encodePacked(r, s, v);
    }

    // ============ Row 1: legacy unbound challengeExit (no ECC call) ============

    function _runUnbound(uint256 n) internal returns (uint256 gasUsed, uint256 proofLen) {
        bytes32 utxoId = _deposit(unboundChain, 100 * 10 ** 18);
        (bytes32 exitId,) = _startExitOn(unboundChain, utxoId);

        // Fully unbound: the "element" the function checks is caller-chosen,
        // not derived from exit.utxoId. We still build a plausible leaf
        // (spend tag for this utxoId) so the Merkle-membership check passes
        // honestly, matching the paper's Pr[win|E]=1 honest-operator path —
        // the point under measurement is the unbound call's cost, not an
        // actual forgery.
        bytes32 spentLeaf = keccak256(abi.encodePacked(utxoId, "SPENT"));
        (bytes32 spendRoot, bytes32[] memory spendProof) = _buildTreeWithTargetAtZero(spentLeaf, n);

        (ECCAccumulator.Point memory spendAccVal,) = _honestAccumulatorAndWitness(spentLeaf);
        vm.prank(operator);
        unboundChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = unboundChain.currentPlasmaBlock();

        uint256 g0 = gasleft();
        unboundChain.challengeExitWithSpendProof(exitId, spentLeaf, spendBlock, spendProof);
        gasUsed = g0 - gasleft();
        proofLen = spendProof.length;
    }

    function testGas_Row1_Unbound_N10() public {
        (uint256 gasUsed, uint256 proofLen) = _runUnbound(10);
        console2.log("=== R1 row 1: unbound challengeExitWithSpendProof (no ECC), n=10 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    function testGas_Row1_Unbound_N1000() public {
        (uint256 gasUsed, uint256 proofLen) = _runUnbound(1000);
        console2.log("=== R1 row 1: unbound challengeExitWithSpendProof (no ECC), n=1000 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    // ============ Row 2: repaired challengeExitWithSignedSpend ============

    function _runRepaired(uint256 n) internal returns (uint256 gasUsed, uint256 proofLen) {
        bytes32 utxoId = _deposit(repairedChain, 100 * 10 ** 18);
        (bytes32 exitId,) = _startExitOn(repairedChain, utxoId);

        (
            bytes32[] memory inputs,
            address[] memory outputs,
            uint256[] memory amounts,
            uint256 nonce,
            bytes memory signature,
        ) = _signedSpendTx(utxoId);

        bytes32 spentLeaf = keccak256(abi.encodePacked(utxoId, "SPENT"));
        (bytes32 spendRoot, bytes32[] memory spendProof) = _buildTreeWithTargetAtZero(spentLeaf, n);
        (ECCAccumulator.Point memory spendAccVal,) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        repairedChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = repairedChain.currentPlasmaBlock();

        uint256 g0 = gasleft();
        repairedChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, nonce, signature, spendBlock, spendProof);
        gasUsed = g0 - gasleft();
        proofLen = spendProof.length;
    }

    function testGas_Row2_Repaired_N10() public {
        (uint256 gasUsed, uint256 proofLen) = _runRepaired(10);
        console2.log("=== R1 row 2: repaired challengeExitWithSignedSpend, n=10 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    function testGas_Row2_Repaired_N1000() public {
        (uint256 gasUsed, uint256 proofLen) = _runRepaired(1000);
        console2.log("=== R1 row 2: repaired challengeExitWithSignedSpend, n=1000 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    // ============ Row 3: MerkleProof.verify alone, same leaf/n as rows 1-2 ============

    function _runVerifyOnly(uint256 n) internal returns (uint256 gasUsed, uint256 proofLen) {
        bytes32 utxoId = keccak256(abi.encodePacked("verify-only-utxo", n));
        bytes32 spentLeaf = keccak256(abi.encodePacked(utxoId, "SPENT"));
        (bytes32 spendRoot, bytes32[] memory spendProof) = _buildTreeWithTargetAtZero(spentLeaf, n);

        uint256 g0 = gasleft();
        bool ok = MerkleProof.verify(spendProof, spendRoot, spentLeaf);
        gasUsed = g0 - gasleft();
        proofLen = spendProof.length;
        assertTrue(ok);
    }

    function testGas_Row3_MerkleVerifyOnly_N10() public {
        (uint256 gasUsed, uint256 proofLen) = _runVerifyOnly(10);
        console2.log("=== R1 row 3: MerkleProof.verify alone, n=10 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    function testGas_Row3_MerkleVerifyOnly_N1000() public {
        (uint256 gasUsed, uint256 proofLen) = _runVerifyOnly(1000);
        console2.log("=== R1 row 3: MerkleProof.verify alone, n=1000 ===");
        console2.log("proof length:", proofLen);
        console2.log("gas:         ", gasUsed);
    }

    // ============ Row 4: ecrecover/ECDSA.recover + EIP-191 hash alone (n-independent) ============

    function testGas_Row4_RecoverOnly() public {
        bytes32 utxoId = keccak256("recover-only-utxo");
        (,,,, bytes memory signature, bytes32 txHash) = _signedSpendTx(utxoId);

        uint256 g0 = gasleft();
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        address signer = ECDSA.recover(digest, signature);
        uint256 gasUsed = g0 - gasleft();

        console2.log("=== R1 row 4: toEthSignedMessageHash + ECDSA.recover alone ===");
        console2.log("gas:   ", gasUsed);
        console2.log("signer:", signer);
    }

    // ============ Bonus: cost of the spend-tag hash phi alone (37-byte preimage) ============

    function testGas_HashPhiOnly() public {
        bytes32 utxoId = keccak256("hash-phi-only-utxo");
        uint256 g0 = gasleft();
        bytes32 spentLeaf = keccak256(abi.encodePacked(utxoId, "SPENT"));
        uint256 gasUsed = g0 - gasleft();
        spentLeaf;
        console2.log("=== R1 bonus: phi(exitId) = keccak256(utxoId || SPENT) alone ===");
        console2.log("gas:", gasUsed);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXO.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/ECCAccumulator.sol";

/**
 * @title RootChainUTXOMerkleExitTest
 * @dev Jalur A — proves the Merkle inclusion gate added to startExit /
 * challengeExitWithSpendProof is the sound authorization boundary, and that
 * the documented ECC forgery (witness' = A - e'*G, always satisfies
 * ECCAccumulator.verifyWithAccumulator regardless of real membership) can no
 * longer bypass exit on its own. See docs/paper2-security-qa.md Q1.
 */
contract RootChainUTXOMerkleExitTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    address public user1 = address(0x2);

    ECCAccumulator.Point internal G =
        ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );
    uint256 internal constant P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F;

    function setUp() public {
        rootChain = new RootChainUTXO(operator);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    // ============ Helpers ============

    /// @dev Commutative pair hash — matches OZ MerkleProof / Hashes.commutativeKeccak256.
    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    /// @dev Builds a 2-leaf tree {leafA, leafB} and returns (root, proofForLeafA).
    function _twoLeafTree(bytes32 leafA, bytes32 leafB)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proofForA)
    {
        root = _hashPair(leafA, leafB);
        proofForA = new bytes32[](1);
        proofForA[0] = leafB;
    }

    /// @dev Honest accumulator + witness for a block committing exactly one
    /// element, mirroring ECCAccumulator.initialize() (value=G) followed by
    /// one ECCAccumulator.add(element) (value = G + element*G). The witness
    /// a correct backend would hand out for `element` is G itself.
    function _honestAccumulatorAndWitness(bytes32 element)
        internal
        view
        returns (ECCAccumulator.Point memory accumulatorValue, ECCAccumulator.Point memory witness)
    {
        ECCAccumulator.Point memory eG = ECCAccumulator.scalarMul(G, uint256(element));
        accumulatorValue = ECCAccumulator.pointAdd(G, eG);
        witness = G;
    }

    /// @dev The exact forgery documented in docs/paper2-security-qa.md Q1:
    /// witness' = A - e'*G. Computable by ANYONE from the public accumulator
    /// value alone, for ANY element — including one never actually committed.
    function _forgeWitness(bytes32 element, ECCAccumulator.Point memory accumulatorValue)
        internal
        view
        returns (ECCAccumulator.Point memory forgedWitness)
    {
        ECCAccumulator.Point memory eG = ECCAccumulator.scalarMul(G, uint256(element));
        ECCAccumulator.Point memory negEG = ECCAccumulator.Point(eG.x, P - eG.y);
        forgedWitness = ECCAccumulator.pointAdd(accumulatorValue, negEG);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    // ============ Tests ============

    /// @dev Happy path: a UTXO genuinely included in the submitted block's
    /// Merkle root, with an honestly-derived ECC witness, lets the owner exit.
    function testStartExit_SucceedsWithValidMerkleProof() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherLeaf = keccak256("unrelated-tx");

        (bytes32 root, bytes32[] memory proof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, root, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, blockNumber, witness, proof);

        (bool canExit, ) = rootChain.canExit(utxoId);
        assertFalse(canExit, "utxo should now have a pending exit");
    }

    /// @dev Core soundness assertion for Jalur A: a UTXO that was NEVER
    /// included in the submitted block cannot be exited, even though anyone
    /// can trivially forge an ECC witness (witness' = A - e'*G) that alone
    /// satisfies the legacy (vacuous) accumulator check. The new Merkle gate
    /// must reject it.
    function testStartExit_RevertsOnForgedWitnessWithoutRealInclusion() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        // Exists as a UTXO record (so ownership/state checks pass) but is NOT
        // part of the block's Merkle tree — simulating an exit attempt for a
        // UTXO that was never actually committed in this block.
        bytes32 notIncludedUtxo = _deposit(user1, 50 * 10 ** 18);

        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 root, ) = _twoLeafTree(realUtxo, otherLeaf);
        (ECCAccumulator.Point memory accVal, ) = _honestAccumulatorAndWitness(realUtxo);

        vm.prank(operator);
        rootChain.submitBlock(accVal, root, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        // Anyone can compute this against the PUBLIC accVal — no operator
        // collusion or secret needed. It satisfies ECCAccumulator.verifyWithAccumulator.
        ECCAccumulator.Point memory forgedWitness = _forgeWitness(notIncludedUtxo, accVal);
        assertTrue(
            ECCAccumulator.verifyWithAccumulator(notIncludedUtxo, forgedWitness, accVal),
            "sanity: forged witness must pass the legacy ECC check on its own"
        );

        bytes32[] memory emptyProof = new bytes32[](0);

        vm.prank(user1);
        vm.expectRevert("Invalid Merkle inclusion proof");
        rootChain.startExit(notIncludedUtxo, blockNumber, forgedWitness, emptyProof);
    }

    /// @dev Even reusing a real sibling proof from a DIFFERENT leaf must fail —
    /// the Merkle root binds a specific leaf, not just "some root exists".
    function testStartExit_RevertsWhenProofDoesNotMatchClaimedLeaf() public {
        bytes32 realUtxo = _deposit(user1, 100 * 10 ** 18);
        bytes32 notIncludedUtxo = _deposit(user1, 50 * 10 ** 18);

        (bytes32 root, bytes32[] memory proofForRealUtxo) = _twoLeafTree(realUtxo, notIncludedUtxo);
        (ECCAccumulator.Point memory accVal, ) = _honestAccumulatorAndWitness(realUtxo);
        ECCAccumulator.Point memory forgedWitness = _forgeWitness(notIncludedUtxo, accVal);

        vm.prank(operator);
        rootChain.submitBlock(accVal, root, 1);
        uint256 blockNumber = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        vm.expectRevert("Invalid Merkle inclusion proof");
        // proofForRealUtxo verifies `realUtxo`, not `notIncludedUtxo`.
        rootChain.startExit(notIncludedUtxo, blockNumber, forgedWitness, proofForRealUtxo);
    }

    /// @dev The leaf a spend-challenge proof must show inclusion of is NOT
    /// the caller-supplied spendingTxHash — it's derived from the exited
    /// utxoId itself (see challengeExitWithSpendProof docs).
    function _spentLeaf(bytes32 utxoId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(utxoId, "SPENT"));
    }

    /// @dev Challenge path mirrors the same gate: a genuinely spent UTXO can be
    /// challenged with a real Merkle proof of the spending tx's inclusion.
    function testChallengeExitWithSpendProof_SucceedsWithValidMerkleProof() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 depositRoot, bytes32[] memory depositProof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, witness, depositProof);

        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));

        // Operator observes utxoId being spent on L2 and commits a new block
        // whose Merkle tree genuinely includes spentLeaf(utxoId). spendingTxHash
        // is passed only for the emitted event — no verification weight.
        bytes32 spendingTxHash = keccak256(abi.encodePacked("spend", utxoId));
        bytes32 spentLeaf = _spentLeaf(utxoId);
        bytes32 otherSpendLeaf = keccak256("unrelated-spend");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, otherSpendLeaf);
        (ECCAccumulator.Point memory spendAccVal, ECCAccumulator.Point memory spendWitness) =
            _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        rootChain.challengeExitWithSpendProof(exitId, spendingTxHash, spendBlock, spendWitness, spendProof);

        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "exit should be challenged");
        assertTrue(exit.processed, "exit should be processed");
    }

    /// @dev Regression test for the soundness gap fixed alongside Jalur B's:
    /// before the fix, the contract verified Merkle inclusion of whatever
    /// `spendingTxHash` the caller supplied, with no binding to `exit.utxoId`
    /// — so ANY later-included leaf (not a genuine spend of THIS utxoId)
    /// could challenge (and thus permanently block) a fully honest exit.
    function testChallengeExitWithSpendProof_RevertsOnUnrelatedLeaf() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 depositRoot, bytes32[] memory depositProof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, witness, depositProof);
        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));

        // A totally unrelated leaf (e.g. a different user's genuine transfer)
        // gets included in a later block — utxoId itself was never spent.
        bytes32 unrelatedLeaf = keccak256(abi.encodePacked("unrelated-tx", uint256(1234)));
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(unrelatedLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ECCAccumulator.Point memory spendWitness) =
            _honestAccumulatorAndWitness(unrelatedLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Invalid spend Merkle proof");
        rootChain.challengeExitWithSpendProof(exitId, unrelatedLeaf, spendBlock, spendWitness, spendProof);

        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertFalse(exit.challenged, "unrelated leaf must not be able to challenge an honest exit");
    }

    /// @dev Same forgery attempt on the challenge path: a spend hash that was
    /// never actually included in any block must not be able to challenge an
    /// honest exit just because the ECC witness can be trivially forged
    /// against the block's public accumulator value.
    function testChallengeExitWithSpendProof_RevertsOnForgedSpendWitness() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherLeaf = keccak256("unrelated-tx");
        (bytes32 depositRoot, bytes32[] memory depositProof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        uint256 depositBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, depositBlock, witness, depositProof);

        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, depositBlock, block.timestamp));

        // Operator submits a real block for some unrelated content...
        bytes32 realLeaf = keccak256("some-other-real-tx");
        bytes32 otherLeaf2 = keccak256("filler");
        (bytes32 spendRoot, ) = _twoLeafTree(realLeaf, otherLeaf2);
        (ECCAccumulator.Point memory spendBlockAccVal, ) = _honestAccumulatorAndWitness(realLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendBlockAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        // ...but the attacker fabricates a spend hash that was never in that
        // block, and forges a witness against its PUBLIC accumulator value.
        bytes32 fakeSpendHash = keccak256("never-happened-spend");
        ECCAccumulator.Point memory forgedSpendWitness = _forgeWitness(fakeSpendHash, spendBlockAccVal);
        assertTrue(
            ECCAccumulator.verifyWithAccumulator(fakeSpendHash, forgedSpendWitness, spendBlockAccVal),
            "sanity: forged spend witness must pass the legacy ECC check on its own"
        );

        bytes32[] memory emptyProof = new bytes32[](0);

        vm.expectRevert("Invalid spend Merkle proof");
        rootChain.challengeExitWithSpendProof(exitId, fakeSpendHash, spendBlock, forgedSpendWitness, emptyProof);
    }
}

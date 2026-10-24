// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/RootChainUTXO.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/NguyenAccumulator.sol";
import "../src/libraries/ECCAccumulator.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/**
 * @title ChallengeExitWithSignedSpendNguyenTest
 * @dev TUGAS_REPO_P7_T1.md B2 — proves challengeExitWithSignedSpend fixes the
 * "malicious operator fabricates a spend tag" gap in
 * challengeExitWithSpendProof (which only checked that SOME spend tag was
 * committed, trusting the operator to have committed it honestly). The new
 * function additionally requires an ECDSA signature from the UTXO's
 * recorded owner over the exact spending tx, recoverable with the same
 * digest/field formula PlasmaChainUTXONguyen.sol's transferUtxo uses on L2
 * (see TUGAS_REPO_P7_T1_JAWABAN.md B0.1).
 */
contract ChallengeExitWithSignedSpendNguyenTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);

    uint256 constant USER1_PK = 0xA11CE;
    uint256 constant ATTACKER_PK = 0xBEEF;
    address public user1;
    address public attacker;
    address public user2 = address(0x4);

    uint256 constant S = 99999;
    uint256 constant X2 = 54321;

    NguyenAccumulator.G1Point W1_FIXED = NguyenAccumulator.G1Point(
        15686555898551227133602083906422253383944961120766672383191982524650970147166,
        9564972299175120124425431391350959216522398166592757150442028172293570310390
    );

    NguyenAccumulator.G2Point SRS_G2_S = NguyenAccumulator.G2Point(
        19944062196999292217340324684523328346976549701272278208037319921883663435799,
        3289570529976017624722293624083213126198260445020874259964014226701140267896,
        15877087189684248937435434723209703660656215357918464329240375840830271805772,
        18006498401679630983400710337483510829996648251608781136986721441334541668416
    );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        attacker = vm.addr(ATTACKER_PK);

        rootChain = new RootChainUTXONguyen(operator, SRS_G2_S, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    function _accumulatorFor(bytes32 utxoId) internal view returns (NguyenAccumulator.G1Point memory) {
        uint256 x1 = uint256(utxoId);
        return NguyenAccumulator.g1ScalarMul(W1_FIXED, x1 + S);
    }

    function _spentTag(bytes32 utxoId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(utxoId, "SPENT"));
    }

    /// @dev Builds the exact L2 txHash formula (PlasmaChainUTXONguyen.sol:184)
    /// and signs it with the EIP-191 personal_sign digest the contract also
    /// uses (see PlasmaChainUTXONguyen.sol:388-390 / our new
    /// ECDSA+MessageHashUtils path).
    function _signSpend(
        uint256 signerPk,
        bytes32[] memory inputUtxoIds,
        address[] memory outputOwners,
        uint256[] memory outputAmounts,
        uint256 nonce
    ) internal pure returns (bytes32 txHash, bytes memory signature) {
        txHash = keccak256(abi.encodePacked(inputUtxoIds, outputOwners, outputAmounts, nonce));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);
        signature = abi.encodePacked(r, s, v);
    }

    function _startHonestExit(bytes32 utxoId) internal returns (bytes32 exitId, uint256 exitBlock) {
        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(utxoId);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        exitBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, exitBlock, W1_FIXED);
        exitId = keccak256(abi.encodePacked(user1, utxoId, exitBlock, block.timestamp));
    }

    function _oneInOneOutSpendArrays(bytes32 utxoId)
        internal
        view
        returns (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts)
    {
        inputs = new bytes32[](1);
        inputs[0] = utxoId;
        outputs = new address[](1);
        outputs[0] = user2;
        amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;
    }

    // ============ B2.1 — malicious operator, no real signed spend ============

    /// @dev Operator fabricates spentTag(utxoId) in the accumulator (exactly
    /// the attack challengeExitWithSpendProof alone is vulnerable to) but has
    /// no real signature from user1, since the UTXO was never actually spent.
    /// Any signature it supplies either fails to recover to user1, or (if it
    /// tries recovering to some other key it controls) fails the owner check.
    /// The honest exit must still finalize normally once challenge reverts.
    function testChallenge_RevertsWhenOperatorFakesSpendTagWithoutSignature() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        // Operator commits spentTag(utxoId) even though nothing was spent.
        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(utxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);

        // Operator signs with ITS OWN key (attacker stands in for "operator
        // has no access to user1's private key") — recovers to the wrong
        // signer, not exit.owner.
        (, bytes memory signature) = _signSpend(ATTACKER_PK, inputs, outputs, amounts, 0);

        vm.expectRevert("Signature not from UTXO owner");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        RootChainUTXONguyen.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.processed, "honest exit must still finalize");
        assertFalse(exit.challenged, "fabricated spend tag without signature must not challenge");
    }

    // ============ B2.2 — genuine signed spend ============

    function testChallenge_SucceedsWithGenuineSignedSpend() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        // Operator observes the real L2 spend and commits spentTag(utxoId).
        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(utxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();
        assertTrue(spendBlock > exitBlock);

        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);

        RootChainUTXONguyen.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "genuine signed spend must challenge the exit");
        assertTrue(exit.processed);
    }

    // ============ B2.3 — wrong signer ============

    function testChallenge_RevertsWhenSignedByWrongAddress() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(ATTACKER_PK, inputs, outputs, amounts, 0);

        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(utxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Signature not from UTXO owner");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);
    }

    // ============ B2.4 — exit.utxoId not among the signed tx's inputs ============

    function testChallenge_RevertsWhenSignedTxDoesNotSpendThisUtxo() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxoId = _deposit(user1, 50 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        // A genuinely signed, genuinely published spend — but of a DIFFERENT
        // UTXO owned by the same user.
        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(otherUtxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(otherUtxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Signed tx does not spend this UTXO");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);
    }

    // ============ B2.5 — spend block too old (<= exit.blockNumber) ============

    function testChallenge_RevertsWhenSpendBlockNotAfterExitBlock() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        vm.expectRevert("Spend must be after creation");
        rootChain.challengeExitWithSignedSpend(
            exitId, inputs, outputs, amounts, 0, signature, exitBlock, W1_FIXED
        );
    }

    // ============ B2.6 — malleable / modified signature ============

    function testChallenge_RevertsOnMalleableSignature() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);

        // Classic ECDSA malleability transform: s' = n - s, v' flipped.
        // ecrecover(digest, v', r, s') recovers to the SAME signer as the
        // original — exactly why OZ ECDSA explicitly rejects s values in the
        // upper half order instead of trusting raw ecrecover.
        uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
        bytes32 sMalleable = bytes32(n - uint256(s));
        uint8 vMalleable = v == 27 ? 28 : 27;
        bytes memory malleableSignature = abi.encodePacked(r, sMalleable, vMalleable);

        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(utxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert();
        rootChain.challengeExitWithSignedSpend(
            exitId, inputs, outputs, amounts, 0, malleableSignature, spendBlock, W1_FIXED
        );
    }

    // ============ B2.7 — claim-binding regression (genuine but unrelated element) ============

    /// @dev Even with a real signature + real spend of exit.utxoId correctly
    /// bound, the witness/proof supplied must still be for
    /// spentTag(exit.utxoId) specifically — a genuine membership proof for
    /// some OTHER real element committed in the same block must not verify.
    function testChallenge_RevertsOnGenuineButUnrelatedMembershipProof() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        // A different, genuinely-committed element lands in the same block —
        // e.g. some unrelated user's transfer tx hash.
        bytes32 unrelatedElement = keccak256(abi.encodePacked("unrelated-tx", uint256(1234)));
        NguyenAccumulator.G1Point memory unrelatedAcc = _accumulatorFor(unrelatedElement);
        vm.prank(operator);
        rootChain.submitBlock(unrelatedAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        // W1_FIXED is a genuine witness for `unrelatedElement` in this block,
        // not for spentTag(utxoId).
        vm.expectRevert("Invalid spend membership proof");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);
    }
}

/**
 * @title ChallengeExitWithSignedSpendMerkleTest
 * @dev Same B2 scenarios as above, for the Merkle gate's
 * challengeExitWithSignedSpend (RootChainUTXO.sol).
 */
contract ChallengeExitWithSignedSpendMerkleTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);

    uint256 constant USER1_PK = 0xA11CE;
    uint256 constant ATTACKER_PK = 0xBEEF;
    address public user1;
    address public attacker;
    address public user2 = address(0x4);

    ECCAccumulator.Point internal G =
        ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        attacker = vm.addr(ATTACKER_PK);

        rootChain = new RootChainUTXO(operator, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _twoLeafTree(bytes32 leafA, bytes32 leafB)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proofForA)
    {
        root = _hashPair(leafA, leafB);
        proofForA = new bytes32[](1);
        proofForA[0] = leafB;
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

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
        vm.stopPrank();
    }

    function _spentLeaf(bytes32 utxoId) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(utxoId, "SPENT"));
    }

    function _signSpend(
        uint256 signerPk,
        bytes32[] memory inputUtxoIds,
        address[] memory outputOwners,
        uint256[] memory outputAmounts,
        uint256 nonce
    ) internal pure returns (bytes32 txHash, bytes memory signature) {
        txHash = keccak256(abi.encodePacked(inputUtxoIds, outputOwners, outputAmounts, nonce));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, digest);
        signature = abi.encodePacked(r, s, v);
    }

    function _startHonestExit(bytes32 utxoId) internal returns (bytes32 exitId, uint256 exitBlock) {
        bytes32 otherLeaf = keccak256("unrelated-deposit-leaf");
        (bytes32 root, bytes32[] memory proof) = _twoLeafTree(utxoId, otherLeaf);
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, root, 1);
        exitBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, exitBlock, witness, proof);
        exitId = keccak256(abi.encodePacked(user1, utxoId, exitBlock, block.timestamp));
    }

    function _oneInOneOutSpendArrays(bytes32 utxoId)
        internal
        view
        returns (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts)
    {
        inputs = new bytes32[](1);
        inputs[0] = utxoId;
        outputs = new address[](1);
        outputs[0] = user2;
        amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;
    }

    // ============ B2.1 ============

    function testChallenge_RevertsWhenOperatorFakesSpendTagWithoutSignature() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        bytes32 spentLeaf = _spentLeaf(utxoId);
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(ATTACKER_PK, inputs, outputs, amounts, 0);

        vm.expectRevert("Signature not from UTXO owner");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);

        vm.warp(block.timestamp + rootChain.EXIT_PERIOD() + 1);
        vm.prank(user1);
        rootChain.finalizeExit(exitId);

        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.processed, "honest exit must still finalize");
        assertFalse(exit.challenged, "fabricated spend leaf without signature must not challenge");
    }

    // ============ B2.2 ============

    function testChallenge_SucceedsWithGenuineSignedSpend() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        bytes32 spentLeaf = _spentLeaf(utxoId);
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();
        assertTrue(spendBlock > exitBlock);

        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);

        RootChainUTXO.Exit memory exit = rootChain.getExit(exitId);
        assertTrue(exit.challenged, "genuine signed spend must challenge the exit");
        assertTrue(exit.processed);
    }

    // ============ B2.3 ============

    function testChallenge_RevertsWhenSignedByWrongAddress() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(ATTACKER_PK, inputs, outputs, amounts, 0);

        bytes32 spentLeaf = _spentLeaf(utxoId);
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Signature not from UTXO owner");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);
    }

    // ============ B2.4 ============

    function testChallenge_RevertsWhenSignedTxDoesNotSpendThisUtxo() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        bytes32 otherUtxoId = _deposit(user1, 50 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(otherUtxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        bytes32 spentLeaf = _spentLeaf(otherUtxoId);
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Signed tx does not spend this UTXO");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);
    }

    // ============ B2.5 ============

    function testChallenge_RevertsWhenSpendBlockNotAfterExitBlock() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        bytes32[] memory emptyProof = new bytes32[](0);

        vm.expectRevert("Spend must be after creation");
        rootChain.challengeExitWithSignedSpend(
            exitId, inputs, outputs, amounts, 0, signature, exitBlock, emptyProof
        );
    }

    // ============ B2.6 ============

    function testChallenge_RevertsOnMalleableSignature() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);

        uint256 n = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
        bytes32 sMalleable = bytes32(n - uint256(s));
        uint8 vMalleable = v == 27 ? 28 : 27;
        bytes memory malleableSignature = abi.encodePacked(r, sMalleable, vMalleable);

        bytes32 spentLeaf = _spentLeaf(utxoId);
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(spentLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert();
        rootChain.challengeExitWithSignedSpend(
            exitId, inputs, outputs, amounts, 0, malleableSignature, spendBlock, spendProof
        );
    }

    // ============ B2.7 ============

    function testChallenge_RevertsOnGenuineButUnrelatedMerkleProof() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);
        (bytes32 exitId, uint256 exitBlock) = _startHonestExit(utxoId);

        (bytes32[] memory inputs, address[] memory outputs, uint256[] memory amounts) =
            _oneInOneOutSpendArrays(utxoId);
        (, bytes memory signature) = _signSpend(USER1_PK, inputs, outputs, amounts, 0);

        bytes32 unrelatedLeaf = keccak256(abi.encodePacked("unrelated-tx", uint256(1234)));
        bytes32 filler = keccak256("filler");
        (bytes32 spendRoot, bytes32[] memory spendProof) = _twoLeafTree(unrelatedLeaf, filler);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(unrelatedLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        vm.expectRevert("Invalid spend Merkle proof");
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);
    }
}

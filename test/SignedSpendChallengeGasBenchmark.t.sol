// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/RootChainUTXONguyen.sol";
import "../src/RootChainUTXO.sol";
import "../src/PlasmaToken.sol";
import "../src/libraries/NguyenAccumulator.sol";
import "../src/libraries/ECCAccumulator.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/**
 * @title SignedSpendChallengeGasBenchmark
 * @dev TUGAS_REPO_P7_T1.md B3 — isolated gas measurement for
 * challengeExitWithSignedSpend, measured with gasleft() around just the call
 * under test (not forge's aggregated --gas-report table, which would mix
 * different n across test functions in the same contract). Compares against
 * the pre-T1 numbers: 213 890 gas (Nguyen, median) and the Merkle gate's
 * challengeExitWithSpendProof which used to range ~38k-2.1M gas depending on
 * the legacy ECC witness (see TUGAS_REPO_P7_T1_JAWABAN.md A2.1).
 */
contract SignedSpendChallengeGasBenchmarkNguyenTest is Test {
    RootChainUTXONguyen public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xA11CE;
    address public user1;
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

    function testGas_ChallengeExitWithSignedSpend() public {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);

        NguyenAccumulator.G1Point memory depositAcc = _accumulatorFor(utxoId);
        vm.prank(operator);
        rootChain.submitBlock(depositAcc, 1);
        uint256 exitBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, exitBlock, W1_FIXED);
        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, exitBlock, block.timestamp));

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = utxoId;
        address[] memory outputs = new address[](1);
        outputs[0] = user2;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;

        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        NguyenAccumulator.G1Point memory spendAcc = _accumulatorFor(_spentTag(utxoId));
        vm.prank(operator);
        rootChain.submitBlock(spendAcc, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        uint256 g0 = gasleft();
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, W1_FIXED);
        uint256 gasUsed = g0 - gasleft();

        console2.log("=== B3: challengeExitWithSignedSpend gas, Nguyen gate ===");
        console2.log("gas:                              ", gasUsed);
        console2.log("old challengeExitWithSpendProof (median, no signature check): 213890");
    }
}

contract SignedSpendChallengeGasBenchmarkMerkleTest is Test {
    RootChainUTXO public rootChain;
    PlasmaToken public token;

    address public operator = address(0x1);
    uint256 constant USER1_PK = 0xA11CE;
    address public user1;
    address public user2 = address(0x4);

    ECCAccumulator.Point internal G =
        ECCAccumulator.Point(
            0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798,
            0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8
        );

    function setUp() public {
        user1 = vm.addr(USER1_PK);
        rootChain = new RootChainUTXO(operator, false);
        token = new PlasmaToken("Test Token", "TEST", 1_000_000 * 10 ** 18);
        token.transfer(user1, 1000 * 10 ** 18);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        vm.startPrank(user);
        token.approve(address(rootChain), amount);
        utxoId = rootChain.deposit(address(token), amount);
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
    /// filler leaves, returns (root, proof for leaf 0). Same odd-node-carried
    /// convention as AccumulatorBenchmark.t.sol::_buildMerkleTreeAndProof.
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

    function _runScenario(uint256 n) internal {
        bytes32 utxoId = _deposit(user1, 100 * 10 ** 18);

        bytes32 otherLeaf = keccak256("unrelated-deposit-leaf");
        bytes32 depositRoot = _hashPair(utxoId, otherLeaf);
        bytes32[] memory depositProof = new bytes32[](1);
        depositProof[0] = otherLeaf;
        (ECCAccumulator.Point memory accVal, ECCAccumulator.Point memory witness) =
            _honestAccumulatorAndWitness(utxoId);

        vm.prank(operator);
        rootChain.submitBlock(accVal, depositRoot, 1);
        uint256 exitBlock = rootChain.currentPlasmaBlock();

        vm.prank(user1);
        rootChain.startExit(utxoId, exitBlock, witness, depositProof);
        bytes32 exitId = keccak256(abi.encodePacked(user1, utxoId, exitBlock, block.timestamp));

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = utxoId;
        address[] memory outputs = new address[](1);
        outputs[0] = user2;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100 * 10 ** 18;

        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputs, amounts, uint256(0)));
        bytes32 digest = MessageHashUtils.toEthSignedMessageHash(txHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(USER1_PK, digest);
        bytes memory signature = abi.encodePacked(r, s, v);

        bytes32 spentLeaf = keccak256(abi.encodePacked(utxoId, "SPENT"));
        (bytes32 spendRoot, bytes32[] memory spendProof) = _buildTreeWithTargetAtZero(spentLeaf, n);
        (ECCAccumulator.Point memory spendAccVal, ) = _honestAccumulatorAndWitness(spentLeaf);

        vm.prank(operator);
        rootChain.submitBlock(spendAccVal, spendRoot, 1);
        uint256 spendBlock = rootChain.currentPlasmaBlock();

        uint256 g0 = gasleft();
        rootChain.challengeExitWithSignedSpend(exitId, inputs, outputs, amounts, 0, signature, spendBlock, spendProof);
        uint256 gasUsed = g0 - gasleft();

        console2.log("=== B3: challengeExitWithSignedSpend gas, Merkle gate (legacy ECC removed) ===");
        console2.log("n (leaves in spend block):        ", n);
        console2.log("proof length:                     ", spendProof.length);
        console2.log("gas:                              ", gasUsed);
    }

    function testGas_ChallengeExitWithSignedSpend_N10() public {
        _runScenario(10);
    }

    function testGas_ChallengeExitWithSignedSpend_N1000() public {
        _runScenario(1000);
    }
}

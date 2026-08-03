// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/PlasmaChainUTXONguyen.sol";

/**
 * @title PlasmaChainUTXONguyenTransferTest
 * @dev Jalur B — L2 ledger tests for PlasmaChainUTXONguyen: deposit, signed
 * transfer (both direct-call and operator-relayed), withdrawal request, and
 * block creation. Mirrors the coverage PlasmaChainUTXO.sol would have (no
 * existing test covered that contract directly — this also serves as the
 * first UTXO-L2 signature-flow test in the repo).
 */
contract PlasmaChainUTXONguyenTransferTest is Test {
    PlasmaChainUTXONguyen public plasmaChain;

    address public operator = address(this);
    address public token = address(0x9);

    uint256 constant ALICE_PK = 0xA11CE;
    uint256 constant BOB_PK = 0xB0B;
    address public alice;
    address public bob;

    function setUp() public {
        plasmaChain = new PlasmaChainUTXONguyen();
        alice = vm.addr(ALICE_PK);
        bob = vm.addr(BOB_PK);
    }

    function _deposit(address user, uint256 amount) internal returns (bytes32 utxoId) {
        utxoId = keccak256(abi.encodePacked(user, token, amount, uint256(1)));
        plasmaChain.createDepositUtxo(utxoId, user, token, amount);
    }

    function _sign(uint256 pk, bytes32 messageHash) internal pure returns (bytes memory) {
        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSignedHash);
        return abi.encodePacked(r, s, v);
    }

    function testCreateDepositUtxo() public {
        bytes32 utxoId = _deposit(alice, 100 ether);

        PlasmaChainUTXONguyen.UTXO memory utxo = plasmaChain.getUtxo(utxoId);
        assertEq(utxo.owner, alice);
        assertEq(utxo.amount, 100 ether);
        assertFalse(utxo.spent);
        assertEq(plasmaChain.getUserBalance(alice, token), 100 ether);
    }

    function testTransferUtxo_DirectCallBySender() public {
        bytes32 utxoId = _deposit(alice, 100 ether);

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = utxoId;
        address[] memory outputOwners = new address[](2);
        outputOwners[0] = bob;
        outputOwners[1] = alice;
        uint256[] memory outputAmounts = new uint256[](2);
        outputAmounts[0] = 30 ether;
        outputAmounts[1] = 70 ether;

        vm.prank(alice);
        plasmaChain.transferUtxo(inputs, outputOwners, outputAmounts, "");

        assertEq(plasmaChain.getUserBalance(bob, token), 30 ether);
        assertEq(plasmaChain.getUserBalance(alice, token), 70 ether);
        assertTrue(plasmaChain.getUtxo(utxoId).spent);
    }

    function testTransferUtxo_OperatorRelayedWithValidSignature() public {
        bytes32 utxoId = _deposit(alice, 100 ether);

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = utxoId;
        address[] memory outputOwners = new address[](1);
        outputOwners[0] = bob;
        uint256[] memory outputAmounts = new uint256[](1);
        outputAmounts[0] = 100 ether;

        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputOwners, outputAmounts, plasmaChain.nonces(alice)));
        bytes memory signature = _sign(ALICE_PK, txHash);

        // msg.sender == operator (address(this)), relaying on Alice's behalf
        plasmaChain.transferUtxo(inputs, outputOwners, outputAmounts, signature);

        assertEq(plasmaChain.getUserBalance(bob, token), 100 ether);
        assertEq(plasmaChain.nonces(alice), 1);
    }

    function testTransferUtxo_RevertsOnInvalidSignature() public {
        bytes32 utxoId = _deposit(alice, 100 ether);

        bytes32[] memory inputs = new bytes32[](1);
        inputs[0] = utxoId;
        address[] memory outputOwners = new address[](1);
        outputOwners[0] = bob;
        uint256[] memory outputAmounts = new uint256[](1);
        outputAmounts[0] = 100 ether;

        bytes32 txHash = keccak256(abi.encodePacked(inputs, outputOwners, outputAmounts, plasmaChain.nonces(alice)));
        // Signed by Bob, not Alice (the actual UTXO owner) — must be rejected.
        bytes memory forgedSignature = _sign(BOB_PK, txHash);

        vm.expectRevert("Invalid signature");
        plasmaChain.transferUtxo(inputs, outputOwners, outputAmounts, forgedSignature);
    }

    function testRequestWithdrawal() public {
        bytes32 utxoId = _deposit(alice, 100 ether);

        vm.prank(alice);
        bytes32 withdrawalTxHash = plasmaChain.requestWithdrawal(utxoId, "");

        assertTrue(plasmaChain.getUtxo(utxoId).spent);
        assertEq(plasmaChain.getUtxo(utxoId).spentInTx, withdrawalTxHash);
    }

    function testCreateBlock_AdvancesBlockNumberAndClearsPending() public {
        _deposit(alice, 100 ether);
        assertEq(plasmaChain.getPendingUtxoCount(), 1);

        uint256 blockNum = plasmaChain.createBlock();

        assertEq(blockNum, 1);
        assertEq(plasmaChain.currentBlock(), 1);
        assertEq(plasmaChain.getPendingUtxoCount(), 0);
    }

    function testCreateBlock_RevertsWhenNothingPending() public {
        vm.expectRevert("Nothing to process");
        plasmaChain.createBlock();
    }
}

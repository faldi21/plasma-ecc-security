// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/**
 * @title PlasmaChainUTXONguyen
 * @dev Layer 2 counterpart of RootChainUTXONguyen.sol — Jalur B of Paper 2.
 *
 * Structurally the same UTXO ledger as PlasmaChainUTXO.sol (deposit, signed
 * transfer, withdrawal request, block creation), but WITHOUT any on-chain
 * accumulator bookkeeping. The pairing (Nguyen) accumulator's update rule
 * (E_new = E_old * (x+s)) requires the secret trapdoor `s`, which by design
 * only ever lives in the operator backend (see NguyenAccumulatorService.ts)
 * — it can never be computed on-chain. So unlike PlasmaChainUTXO's
 * `createBlock()`, which updates an on-chain ECCAccumulator incrementally,
 * this contract's `createBlock()` only advances the block counter and
 * timestamps pending UTXOs; the actual accumulator commitment lives solely
 * on L1 (RootChainUTXONguyen.submitBlock), computed off-chain by the backend
 * that holds `s`.
 *
 * Scope note (Paper 2, Jalur B minimal integration): `aggregateForWithdrawal`
 * and batch transfer/deposit variants from PlasmaChainUTXO.sol are
 * intentionally not ported here — this contract demonstrates the exit-gate
 * end-to-end (deposit -> transfer -> exit), not full feature parity with the
 * ECC baseline's throughput/aggregation tooling.
 */
contract PlasmaChainUTXONguyen {
    // ============ STRUCTS ============

    struct UTXO {
        bytes32 utxoId;         // Unique identifier
        address owner;          // Current owner
        address token;          // Token address
        uint256 amount;         // Amount
        uint256 createdInBlock; // Block where created
        bool spent;             // Whether spent
        bytes32 spentInTx;      // Transaction that spent this UTXO
    }

    struct Block {
        uint256 blockNumber;
        uint256 timestamp;
    }

    // ============ STATE VARIABLES ============

    // UTXO storage
    mapping(bytes32 => UTXO) public utxos;
    mapping(address => bytes32[]) public userUtxos;
    mapping(bytes32 => bool) public processedDeposits;

    // Block storage
    mapping(uint256 => Block) public blocks;
    uint256 public currentBlock;

    // Pending transactions for next block
    bytes32[] public pendingUtxos;

    // Nonces for replay protection
    mapping(address => uint256) public nonces;

    // Operator
    address public operator;

    // ============ EVENTS ============

    event UtxoCreated(
        bytes32 indexed utxoId,
        address indexed owner,
        address indexed token,
        uint256 amount,
        uint256 blockNumber
    );

    event UtxoSpent(
        bytes32 indexed utxoId,
        bytes32 indexed spendingTxHash
    );

    event TransferExecuted(
        bytes32 indexed txHash,
        address indexed sender,
        bytes32[] inputUtxoIds,
        bytes32[] outputUtxoIds
    );

    event WithdrawalRequested(
        bytes32 indexed withdrawalTxHash,
        address indexed user,
        address indexed token,
        uint256 amount,
        bytes32 utxoId
    );

    event BlockCreated(
        uint256 indexed blockNumber,
        uint256 utxoCount
    );

    // ============ MODIFIERS ============

    modifier onlyOperator() {
        require(msg.sender == operator, "Only operator");
        _;
    }

    // ============ CONSTRUCTOR ============

    constructor() {
        operator = msg.sender;
    }

    // ============ DEPOSIT UTXO CREATION ============

    /**
     * @dev Create UTXO from L1 deposit. Called by operator when a deposit is
     * relayed from RootChainUTXONguyen.
     */
    function createDepositUtxo(
        bytes32 depositUtxoId,
        address user,
        address token,
        uint256 amount
    ) external onlyOperator returns (bytes32) {
        require(!processedDeposits[depositUtxoId], "Deposit already processed");
        require(user != address(0), "Invalid user");
        require(amount > 0, "Invalid amount");

        utxos[depositUtxoId] = UTXO({
            utxoId: depositUtxoId,
            owner: user,
            token: token,
            amount: amount,
            createdInBlock: currentBlock + 1,
            spent: false,
            spentInTx: bytes32(0)
        });

        userUtxos[user].push(depositUtxoId);
        processedDeposits[depositUtxoId] = true;
        pendingUtxos.push(depositUtxoId);

        emit UtxoCreated(depositUtxoId, user, token, amount, currentBlock + 1);

        return depositUtxoId;
    }

    // ============ UTXO TRANSFER ============

    /**
     * @dev Transfer UTXOs - spend inputs and create outputs.
     * @param inputUtxoIds Array of input UTXO IDs to spend
     * @param outputOwners Array of output owners
     * @param outputAmounts Array of output amounts
     * @param signature User's signature (for operator relay)
     */
    function transferUtxo(
        bytes32[] calldata inputUtxoIds,
        address[] calldata outputOwners,
        uint256[] calldata outputAmounts,
        bytes memory signature
    ) external returns (bytes32[] memory) {
        require(inputUtxoIds.length > 0, "No inputs");
        require(outputOwners.length > 0 && outputOwners.length <= 2, "Invalid outputs");
        require(outputOwners.length == outputAmounts.length, "Output array mismatch");

        UTXO storage firstInput = utxos[inputUtxoIds[0]];
        require(firstInput.utxoId != bytes32(0), "Input UTXO not found");
        require(!firstInput.spent, "Input UTXO already spent");

        address sender = firstInput.owner;
        address token = firstInput.token;
        uint256 totalInput = firstInput.amount;

        for (uint256 i = 1; i < inputUtxoIds.length; i++) {
            UTXO storage input = utxos[inputUtxoIds[i]];
            require(input.utxoId != bytes32(0) && !input.spent, "Invalid input");
            require(input.owner == sender && input.token == token, "Input mismatch");
            totalInput += input.amount;
        }

        uint256 totalOutput = _sumOutputs(outputOwners, outputAmounts);
        require(totalOutput == totalInput, "Input/output amount mismatch");

        bytes32 txHash = keccak256(abi.encodePacked(inputUtxoIds, outputOwners, outputAmounts, nonces[sender]));
        _verifyAuth(txHash, signature, sender);

        _markInputsSpent(inputUtxoIds, txHash);

        bytes32[] memory outputUtxoIds = _createOutputs(txHash, token, outputOwners, outputAmounts);

        nonces[sender]++;
        emit TransferExecuted(txHash, sender, inputUtxoIds, outputUtxoIds);

        return outputUtxoIds;
    }

    function _sumOutputs(address[] calldata owners, uint256[] calldata amounts) internal pure returns (uint256) {
        uint256 total = 0;
        for (uint256 i = 0; i < amounts.length; i++) {
            require(owners[i] != address(0) && amounts[i] > 0, "Invalid output");
            total += amounts[i];
        }
        return total;
    }

    function _verifyAuth(bytes32 txHash, bytes memory signature, address sender) internal view {
        if (msg.sender == sender) return;
        if (msg.sender == operator) {
            require(verifySignature(txHash, signature, sender), "Invalid signature");
            return;
        }
        revert("Unauthorized");
    }

    function _markInputsSpent(bytes32[] calldata inputUtxoIds, bytes32 txHash) internal {
        for (uint256 i = 0; i < inputUtxoIds.length; i++) {
            utxos[inputUtxoIds[i]].spent = true;
            utxos[inputUtxoIds[i]].spentInTx = txHash;
            emit UtxoSpent(inputUtxoIds[i], txHash);
        }
    }

    function _createOutputs(
        bytes32 txHash,
        address token,
        address[] calldata outputOwners,
        uint256[] calldata outputAmounts
    ) internal returns (bytes32[] memory) {
        bytes32[] memory outputUtxoIds = new bytes32[](outputOwners.length);
        uint256 nextBlock = currentBlock + 1;

        for (uint256 i = 0; i < outputOwners.length; i++) {
            bytes32 outputUtxoId = keccak256(abi.encodePacked(txHash, i, block.timestamp));

            utxos[outputUtxoId] = UTXO({
                utxoId: outputUtxoId,
                owner: outputOwners[i],
                token: token,
                amount: outputAmounts[i],
                createdInBlock: nextBlock,
                spent: false,
                spentInTx: bytes32(0)
            });

            userUtxos[outputOwners[i]].push(outputUtxoId);
            outputUtxoIds[i] = outputUtxoId;
            pendingUtxos.push(outputUtxoId);

            emit UtxoCreated(outputUtxoId, outputOwners[i], token, outputAmounts[i], nextBlock);
        }

        return outputUtxoIds;
    }

    // ============ WITHDRAWAL REQUEST ============

    /**
     * @dev Request withdrawal - spend UTXO on L2 to claim on L1.
     * @param utxoId The UTXO to withdraw
     * @param signature User's signature (for operator relay)
     */
    function requestWithdrawal(
        bytes32 utxoId,
        bytes memory signature
    ) external returns (bytes32) {
        UTXO storage utxo = utxos[utxoId];

        require(utxo.utxoId != bytes32(0), "UTXO not found");
        require(!utxo.spent, "UTXO already spent");

        address user = utxo.owner;

        bytes32 withdrawalTxHash = keccak256(abi.encodePacked(
            utxoId,
            "WITHDRAWAL",
            nonces[user],
            block.timestamp
        ));

        if (msg.sender == user) {
            // Direct user call
        } else if (msg.sender == operator) {
            bytes32 messageHash = keccak256(abi.encodePacked(utxoId, nonces[user]));
            require(verifySignature(messageHash, signature, user), "Invalid signature");
        } else {
            revert("Only owner or operator can withdraw");
        }

        utxo.spent = true;
        utxo.spentInTx = withdrawalTxHash;

        pendingUtxos.push(withdrawalTxHash);

        nonces[user]++;

        emit UtxoSpent(utxoId, withdrawalTxHash);
        emit WithdrawalRequested(withdrawalTxHash, user, utxo.token, utxo.amount, utxoId);

        return withdrawalTxHash;
    }

    // ============ BLOCK CREATION ============

    /**
     * @dev Create new block from pending UTXOs. No accumulator update here —
     * see file-level docs: the pairing accumulator's commitment is computed
     * off-chain by the backend (which holds the secret `s`) and submitted
     * directly to RootChainUTXONguyen.submitBlock on L1.
     */
    function createBlock() external onlyOperator returns (uint256) {
        require(pendingUtxos.length > 0, "Nothing to process");

        // createdInBlock is already stamped at creation time (currentBlock+1,
        // see createDepositUtxo/_createOutputs) — nothing to update here.
        currentBlock++;
        blocks[currentBlock] = Block({
            blockNumber: currentBlock,
            timestamp: block.timestamp
        });

        emit BlockCreated(currentBlock, pendingUtxos.length);
        delete pendingUtxos;

        return currentBlock;
    }

    // ============ VIEW FUNCTIONS ============

    function getUtxo(bytes32 utxoId) external view returns (UTXO memory) {
        return utxos[utxoId];
    }

    function getUserUtxos(address user) external view returns (bytes32[] memory) {
        return userUtxos[user];
    }

    function getUnspentUtxos(address user) external view returns (bytes32[] memory) {
        bytes32[] memory allUtxos = userUtxos[user];
        uint256 count = 0;

        for (uint256 i = 0; i < allUtxos.length; i++) {
            if (!utxos[allUtxos[i]].spent) {
                count++;
            }
        }

        bytes32[] memory unspent = new bytes32[](count);
        uint256 j = 0;
        for (uint256 i = 0; i < allUtxos.length; i++) {
            if (!utxos[allUtxos[i]].spent) {
                unspent[j] = allUtxos[i];
                j++;
            }
        }

        return unspent;
    }

    function getUserBalance(address user, address token) external view returns (uint256) {
        bytes32[] memory allUtxos = userUtxos[user];
        uint256 total = 0;

        for (uint256 i = 0; i < allUtxos.length; i++) {
            UTXO storage utxo = utxos[allUtxos[i]];
            if (!utxo.spent && utxo.token == token) {
                total += utxo.amount;
            }
        }

        return total;
    }

    function getBlock(uint256 blockNumber) external view returns (Block memory) {
        return blocks[blockNumber];
    }

    function getPendingUtxoCount() external view returns (uint256) {
        return pendingUtxos.length;
    }

    // ============ HELPER FUNCTIONS ============

    function verifySignature(
        bytes32 messageHash,
        bytes memory signature,
        address signer
    ) internal pure returns (bool) {
        bytes32 ethSignedMessageHash = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash)
        );

        (uint8 v, bytes32 r, bytes32 s) = splitSignature(signature);
        address recoveredSigner = ecrecover(ethSignedMessageHash, v, r, s);

        return recoveredSigner == signer;
    }

    function splitSignature(bytes memory sig)
        internal
        pure
        returns (uint8, bytes32, bytes32)
    {
        require(sig.length == 65, "Invalid signature length");

        bytes32 r;
        bytes32 s;
        uint8 v;

        assembly {
            r := mload(add(sig, 32))
            s := mload(add(sig, 64))
            v := byte(0, mload(add(sig, 96)))
        }

        return (v, r, s);
    }
}

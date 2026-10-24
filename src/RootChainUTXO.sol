// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import "./libraries/ECCAccumulator.sol";

/**
 * @title RootChainUTXO
 * @dev Contract utama di Layer 1 untuk mengelola Plasma chain dengan UTXO model
 *
 * UTXO Model:
 * - Setiap deposit membuat UTXO unik
 * - Transfer di L2 consume UTXO lama, create UTXO baru
 * - Hanya unspent UTXO yang bisa di-withdraw
 * - Mencegah double-spending
 */
contract RootChainUTXO is ReentrancyGuard, Ownable {
    using SafeERC20 for IERC20;
    using ECCAccumulator for ECCAccumulator.Accumulator;

    // ============ STRUCTS ============

    struct PlasmaBlock {
        uint256 blockNumber;
        ECCAccumulator.Point accumulatorValue;
        bytes32 merkleRoot;
        uint256 timestamp;
        address operator;
        uint256 transactionCount;
    }

    struct UTXO {
        bytes32 utxoId;         // Unique identifier
        address owner;          // Current owner
        address token;          // Token address (address(0) for ETH)
        uint256 amount;         // Amount in this UTXO
        uint256 createdInBlock; // Block where UTXO was created
        bool spent;             // Whether UTXO has been spent on L2
        bool exited;            // Whether UTXO has been exited (withdrawn)
    }

    struct Exit {
        address owner;
        bytes32 utxoId;
        address token;
        uint256 amount;
        uint256 blockNumber;
        uint256 exitTime;
        bool processed;
        bool challenged;
    }

    // ============ STATE VARIABLES ============

    // Block tracking
    mapping(uint256 => PlasmaBlock) public plasmaBlocks;
    uint256 public currentPlasmaBlock;

    // UTXO tracking
    mapping(bytes32 => UTXO) public utxos;
    mapping(address => bytes32[]) public userUtxos;
    uint256 public depositNonce;

    // Exit tracking
    mapping(bytes32 => Exit) public exits;
    mapping(bytes32 => bool) public exitedUtxos;

    // Accumulator
    ECCAccumulator.Accumulator private accumulator;

    // Config
    uint256 public constant EXIT_PERIOD = 7 minutes;      // For testing (production: 7 days)
    uint256 public constant CHALLENGE_PERIOD = 4 minutes; // For testing (production: 3 days)

    address public plasmaOperator;
    bool public isPlasmaActive;

    /// @dev Locked at deploy time, per TUGAS_REPO_LANJUTAN_2.md Tugas 1.
    /// When true, the registry-trust exit-cancellation path
    /// (syncUtxoSpent/batchSyncUtxoSpent/challengeExitSimple) is disabled —
    /// double-exit defense for this gate then relies entirely on
    /// challengeExitWithSignedSpend (owner-signed spend + membership proof),
    /// which a malicious operator cannot forge. When false (preventive),
    /// behavior is unchanged from before this flag existed: the operator is
    /// trusted to only call syncUtxoSpent/batchSyncUtxoSpent for genuinely
    /// spent UTXOs, since nothing on-chain proves that claim in this mode.
    bool public immutable reactiveMode;

    // ============ EVENTS ============

    event DepositCreated(
        bytes32 indexed utxoId,
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 depositNonce
    );

    event BlockSubmitted(
        uint256 indexed blockNumber,
        ECCAccumulator.Point accumulatorValue,
        bytes32 merkleRoot
    );

    event UtxoSpentSynced(
        bytes32 indexed utxoId,
        bytes32 indexed spendingTxHash
    );

    event ExitStarted(
        bytes32 indexed exitId,
        address indexed user,
        uint256 amount,
        bytes32 indexed utxoId
    );

    event ExitFinalized(
        bytes32 indexed exitId,
        address indexed user,
        uint256 amount
    );

    event ExitChallenged(
        bytes32 indexed exitId,
        address indexed challenger,
        bytes32 spendingTxHash
    );

    event ExitUtxoRegistered(
        bytes32 indexed exitUtxoId,
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 blockNumber
    );

    // ============ MODIFIERS ============

    modifier onlyOperator() {
        require(msg.sender == plasmaOperator, "Only operator");
        _;
    }

    modifier plasmaActive() {
        require(isPlasmaActive, "Plasma chain not active");
        _;
    }

    // ============ CONSTRUCTOR ============

    constructor(address _operator, bool _reactiveMode) Ownable(msg.sender) {
        plasmaOperator = _operator;
        isPlasmaActive = true;
        reactiveMode = _reactiveMode;
        accumulator.initialize();
    }

    // ============ DEPOSIT FUNCTIONS ============

    /**
     * @dev Deposit ERC20 token ke Plasma chain
     * Creates a new UTXO for the deposited amount
     */
    function deposit(address token, uint256 amount) external nonReentrant plasmaActive returns (bytes32) {
        require(amount > 0, "Amount must be greater than 0");
        require(token != address(0), "Use depositETH for ETH");

        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        bytes32 utxoId = _createDepositUtxo(msg.sender, token, amount);

        return utxoId;
    }

    /**
     * @dev Deposit ETH ke Plasma chain
     * Creates a new UTXO for the deposited ETH
     */
    function depositETH() external payable nonReentrant plasmaActive returns (bytes32) {
        require(msg.value > 0, "Must send ETH");

        bytes32 utxoId = _createDepositUtxo(msg.sender, address(0), msg.value);

        return utxoId;
    }

    /**
     * @dev Internal function to create a deposit UTXO
     */
    function _createDepositUtxo(
        address user,
        address token,
        uint256 amount
    ) internal returns (bytes32) {
        depositNonce++;

        // Generate unique UTXO ID
        bytes32 utxoId = keccak256(abi.encodePacked(
            user,
            token,
            amount,
            depositNonce,
            block.timestamp,
            block.number
        ));

        // Create UTXO record
        utxos[utxoId] = UTXO({
            utxoId: utxoId,
            owner: user,
            token: token,
            amount: amount,
            createdInBlock: 0,  // Will be set when included in L2 block
            spent: false,
            exited: false
        });

        // Add to user's UTXO list
        userUtxos[user].push(utxoId);

        emit DepositCreated(utxoId, user, token, amount, depositNonce);

        return utxoId;
    }

    // ============ BLOCK SUBMISSION ============

    /**
     * @dev Submit block dari Plasma operator
     * Block berisi accumulator value dari semua transaksi termasuk UTXO,
     * serta Merkle root (sound inclusion commitment dipakai startExit/challenge).
     * ECC accumulatorValue tetap disimpan sebagai O(1) commitment (lihat
     * docs/paper2-security-qa.md Q2) tapi bukan lagi satu-satunya gerbang exit.
     */
    function submitBlock(
        ECCAccumulator.Point memory accumulatorValue,
        bytes32 merkleRoot,
        uint256 transactionCount
    ) external onlyOperator {
        currentPlasmaBlock++;

        accumulator.value = accumulatorValue;

        plasmaBlocks[currentPlasmaBlock] = PlasmaBlock({
            blockNumber: currentPlasmaBlock,
            accumulatorValue: accumulatorValue,
            merkleRoot: merkleRoot,
            timestamp: block.timestamp,
            operator: msg.sender,
            transactionCount: transactionCount
        });

        emit BlockSubmitted(currentPlasmaBlock, accumulatorValue, merkleRoot);
    }

    /**
     * @dev Operator sync UTXO spent status from L2
     * Called when a UTXO is spent on L2 (transfer or L2 withdrawal request)
     */
    function syncUtxoSpent(
        bytes32 utxoId,
        bytes32 spendingTxHash
    ) external onlyOperator {
        require(!reactiveMode, "Disabled in reactive mode");

        UTXO storage utxo = utxos[utxoId];
        require(utxo.utxoId != bytes32(0), "UTXO does not exist");
        require(!utxo.spent, "UTXO already marked as spent");

        utxo.spent = true;

        emit UtxoSpentSynced(utxoId, spendingTxHash);
    }

    /**
     * @dev Batch sync multiple UTXOs as spent
     * More gas efficient for multiple updates
     */
    function batchSyncUtxoSpent(
        bytes32[] calldata utxoIds,
        bytes32[] calldata spendingTxHashes
    ) external onlyOperator {
        require(!reactiveMode, "Disabled in reactive mode");
        require(utxoIds.length == spendingTxHashes.length, "Array length mismatch");

        for (uint256 i = 0; i < utxoIds.length; i++) {
            UTXO storage utxo = utxos[utxoIds[i]];
            if (utxo.utxoId != bytes32(0) && !utxo.spent) {
                utxo.spent = true;
                emit UtxoSpentSynced(utxoIds[i], spendingTxHashes[i]);
            }
        }
    }

    /**
     * @dev Update UTXO block number when included in L2 block
     */
    function updateUtxoBlock(
        bytes32 utxoId,
        uint256 blockNumber
    ) external onlyOperator {
        UTXO storage utxo = utxos[utxoId];
        require(utxo.utxoId != bytes32(0), "UTXO does not exist");
        require(utxo.createdInBlock == 0, "Block already set");

        utxo.createdInBlock = blockNumber;
    }

    /**
     * @dev Register an Exit UTXO created from L2 aggregation
     * This allows users to withdraw arbitrary amounts (up to their L2 balance)
     * by aggregating multiple L2 UTXOs into a single Exit UTXO.
     *
     * Called by operator after aggregateForWithdrawal on L2.
     * The Exit UTXO is created on L1 so user can start exit process.
     *
     * @param exitUtxoId The UTXO ID generated on L2 (from aggregateForWithdrawal)
     * @param user The owner of the Exit UTXO
     * @param token The token address
     * @param amount The amount to withdraw
     * @param blockNumber The L2 block where Exit UTXO was created
     */
    function registerExitUtxo(
        bytes32 exitUtxoId,
        address user,
        address token,
        uint256 amount,
        uint256 blockNumber
    ) external onlyOperator {
        require(utxos[exitUtxoId].utxoId == bytes32(0), "Exit UTXO already registered");
        require(user != address(0), "Invalid user address");
        require(amount > 0, "Invalid amount");
        require(blockNumber > 0 && blockNumber <= currentPlasmaBlock, "Invalid block number");

        // Create UTXO record for the Exit UTXO
        utxos[exitUtxoId] = UTXO({
            utxoId: exitUtxoId,
            owner: user,
            token: token,
            amount: amount,
            createdInBlock: blockNumber,
            spent: false,
            exited: false
        });

        // Add to user's UTXO list
        userUtxos[user].push(exitUtxoId);

        emit ExitUtxoRegistered(exitUtxoId, user, token, amount, blockNumber);
    }

    // ============ EXIT FUNCTIONS ============

    /**
     * @dev Start exit process for a UTXO
     * User must prove UTXO inclusion in a block using a Merkle inclusion
     * proof (sound — see docs/paper2-security-qa.md). The ECC witness check
     * is retained for O(1)-commitment comparison with Paper 1 but is NOT
     * relied upon for exit authorization, since it is forgeable by anyone
     * (witness' = A - e'*G always verifies against the additive accumulator).
     */
    function startExit(
        bytes32 utxoId,
        uint256 blockNumber,
        ECCAccumulator.Point memory witness,
        bytes32[] calldata merkleProof
    ) external nonReentrant {
        UTXO storage utxo = utxos[utxoId];

        // Validate UTXO exists and ownership
        require(utxo.utxoId != bytes32(0), "UTXO does not exist");
        require(utxo.owner == msg.sender, "Not UTXO owner");
        require(!utxo.spent, "UTXO already spent on L2");
        require(!utxo.exited, "UTXO already exited");
        require(!exitedUtxos[utxoId], "UTXO already has pending exit");
        require(blockNumber <= currentPlasmaBlock, "Invalid block number");

        PlasmaBlock storage plasmaBlock = plasmaBlocks[blockNumber];

        // Sound membership gate: Merkle inclusion proof against the block's root.
        require(
            MerkleProof.verify(merkleProof, plasmaBlock.merkleRoot, utxoId),
            "Invalid Merkle inclusion proof"
        );

        // Legacy ECC witness check retained for benchmarking purposes only —
        // does NOT provide membership soundness (kept non-blocking on its own).
        require(
            ECCAccumulator.verifyWithAccumulator(utxoId, witness, plasmaBlock.accumulatorValue),
            "Invalid UTXO proof"
        );

        // Create exit
        bytes32 exitId = keccak256(abi.encodePacked(
            msg.sender,
            utxoId,
            blockNumber,
            block.timestamp
        ));

        require(exits[exitId].owner == address(0), "Exit already exists");

        exits[exitId] = Exit({
            owner: msg.sender,
            utxoId: utxoId,
            token: utxo.token,
            amount: utxo.amount,
            blockNumber: blockNumber,
            exitTime: block.timestamp + EXIT_PERIOD,
            processed: false,
            challenged: false
        });

        exitedUtxos[utxoId] = true;

        emit ExitStarted(exitId, msg.sender, utxo.amount, utxoId);
    }

    /**
     * @dev Finalize exit after challenge period
     * Transfers tokens/ETH back to user
     */
    function finalizeExit(bytes32 exitId) external nonReentrant {
        Exit storage exit = exits[exitId];

        require(exit.owner == msg.sender, "Not exit owner");
        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit was challenged");
        require(block.timestamp >= exit.exitTime, "Exit period not ended");

        exit.processed = true;

        // Mark UTXO as exited
        utxos[exit.utxoId].exited = true;

        // Transfer funds
        if (exit.token == address(0)) {
            // Withdraw ETH
            (bool success, ) = payable(exit.owner).call{value: exit.amount}("");
            require(success, "ETH transfer failed");
        } else {
            // Withdraw ERC20
            IERC20(exit.token).safeTransfer(exit.owner, exit.amount);
        }

        emit ExitFinalized(exitId, exit.owner, exit.amount);
    }

    /**
     * @dev Challenge exit with a spending tx signed by the UTXO's owner —
     * see RootChainUTXONguyen.challengeExitWithSignedSpend for full docs on
     * why this requires signed-spend authorization instead of trusting that
     * an operator-committed spend tag was committed honestly. Same semantics
     * here, just with a Merkle inclusion proof instead of a pairing witness
     * for the spentLeaf membership check.
     *
     * The unauthenticated predecessor of this function
     * (`challengeExitWithSpendProof`, which verified spend-tag membership
     * alone with no owner signature) has been removed from this production
     * contract per TUGAS_REPO_LANJUTAN.md Tugas 1 — while callable, it let a
     * malicious operator fabricate a spend tag for an unspent UTXO and
     * cancel any honest exit through it, independently of whether this
     * signed-spend function existed. A verbatim copy is kept for gas
     * benchmarking only, on a test-only derived contract that is never
     * deployed — see test/legacy/LegacyChallengeExitWithSpendProof.sol.
     */
    function challengeExitWithSignedSpend(
        bytes32 exitId,
        bytes32[] calldata inputUtxoIds,
        address[] calldata outputOwners,
        uint256[] calldata outputAmounts,
        uint256 nonce,
        bytes calldata signature,
        uint256 spendBlockNumber,
        bytes32[] calldata spendMerkleProof
    ) external {
        Exit storage exit = exits[exitId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        require(spendBlockNumber > exit.blockNumber, "Spend must be after creation");
        require(spendBlockNumber <= currentPlasmaBlock, "Invalid spend block");

        bool utxoIsAnInput = false;
        for (uint256 i = 0; i < inputUtxoIds.length; i++) {
            if (inputUtxoIds[i] == exit.utxoId) {
                utxoIsAnInput = true;
                break;
            }
        }
        require(utxoIsAnInput, "Signed tx does not spend this UTXO");

        bytes32 txHash = keccak256(abi.encodePacked(inputUtxoIds, outputOwners, outputAmounts, nonce));
        address signer = ECDSA.recover(MessageHashUtils.toEthSignedMessageHash(txHash), signature);
        require(signer == exit.owner, "Signature not from UTXO owner");

        PlasmaBlock storage spendBlock = plasmaBlocks[spendBlockNumber];
        bytes32 spentLeaf = keccak256(abi.encodePacked(exit.utxoId, "SPENT"));

        require(
            MerkleProof.verify(spendMerkleProof, spendBlock.merkleRoot, spentLeaf),
            "Invalid spend Merkle proof"
        );

        exit.challenged = true;
        exit.processed = true;

        utxos[exit.utxoId].spent = true;

        emit ExitChallenged(exitId, msg.sender, txHash);
    }

    /**
     * @dev Simple challenge if operator already synced UTXO as spent.
     * Disabled in reactive mode — in that mode utxo.spent can only become
     * true through challengeExitWithSignedSpend's verified signature +
     * membership check, so there is nothing left for this function to add,
     * and keeping it open would let an operator who maliciously set
     * utxo.spent via a (disabled) sync path cancel an honest exit anyway.
     */
    function challengeExitSimple(bytes32 exitId) external {
        require(!reactiveMode, "Disabled in reactive mode");

        Exit storage exit = exits[exitId];
        UTXO storage utxo = utxos[exit.utxoId];

        require(!exit.processed, "Exit already processed");
        require(!exit.challenged, "Exit already challenged");
        require(block.timestamp < exit.exitTime, "Challenge period ended");

        // Check if UTXO is already marked as spent by operator
        require(utxo.spent, "UTXO not marked as spent");

        // Mark exit as challenged
        exit.challenged = true;
        exit.processed = true;

        emit ExitChallenged(exitId, msg.sender, bytes32(0));
    }

    // ============ VIEW FUNCTIONS ============

    /**
     * @dev Get UTXO details
     */
    function getUtxo(bytes32 utxoId) external view returns (UTXO memory) {
        return utxos[utxoId];
    }

    /**
     * @dev Get all UTXOs for a user
     */
    function getUserUtxos(address user) external view returns (bytes32[] memory) {
        return userUtxos[user];
    }

    /**
     * @dev Get unspent UTXOs for a user
     */
    function getUnspentUtxos(address user) external view returns (bytes32[] memory) {
        bytes32[] memory allUtxos = userUtxos[user];
        uint256 count = 0;

        // Count unspent
        for (uint256 i = 0; i < allUtxos.length; i++) {
            UTXO storage utxo = utxos[allUtxos[i]];
            if (!utxo.spent && !utxo.exited) {
                count++;
            }
        }

        // Create result array
        bytes32[] memory unspent = new bytes32[](count);
        uint256 j = 0;
        for (uint256 i = 0; i < allUtxos.length; i++) {
            UTXO storage utxo = utxos[allUtxos[i]];
            if (!utxo.spent && !utxo.exited) {
                unspent[j] = allUtxos[i];
                j++;
            }
        }

        return unspent;
    }

    /**
     * @dev Get user's total balance from unspent UTXOs
     */
    function getUserBalance(address user, address token) external view returns (uint256) {
        bytes32[] memory allUtxos = userUtxos[user];
        uint256 total = 0;

        for (uint256 i = 0; i < allUtxos.length; i++) {
            UTXO storage utxo = utxos[allUtxos[i]];
            if (!utxo.spent && !utxo.exited && utxo.token == token) {
                total += utxo.amount;
            }
        }

        return total;
    }

    /**
     * @dev Get current accumulator value
     */
    function getAccumulatorValue() external view returns (ECCAccumulator.Point memory) {
        return accumulator.getValue();
    }

    /**
     * @dev Get exit details
     */
    function getExit(bytes32 exitId) external view returns (Exit memory) {
        return exits[exitId];
    }

    /**
     * @dev Check if UTXO can be exited
     */
    function canExit(bytes32 utxoId) external view returns (bool, string memory) {
        UTXO storage utxo = utxos[utxoId];

        if (utxo.utxoId == bytes32(0)) {
            return (false, "UTXO does not exist");
        }
        if (utxo.spent) {
            return (false, "UTXO already spent on L2");
        }
        if (utxo.exited) {
            return (false, "UTXO already exited");
        }
        if (exitedUtxos[utxoId]) {
            return (false, "UTXO has pending exit");
        }

        return (true, "Can exit");
    }

    // ============ ADMIN FUNCTIONS ============

    /**
     * @dev Emergency pause Plasma chain
     */
    function pausePlasma() external onlyOwner {
        isPlasmaActive = false;
    }

    /**
     * @dev Resume Plasma chain
     */
    function resumePlasma() external onlyOwner {
        isPlasmaActive = true;
    }

    /**
     * @dev Update operator
     */
    function updateOperator(address newOperator) external onlyOwner {
        require(newOperator != address(0), "Invalid operator");
        plasmaOperator = newOperator;
    }
}

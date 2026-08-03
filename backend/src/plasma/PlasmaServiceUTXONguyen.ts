import {
  createPublicClient,
  createWalletClient,
  http,
  type Address,
  type Hash,
  type Hex,
  parseEventLogs,
  formatEther,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { NguyenAccumulatorService } from '../accumulator/NguyenAccumulatorService.js';
import { envConfig } from '../config/env.js';
import { rootChainUtxoNguyenAbi, plasmaChainUtxoNguyenAbi } from '../config/abis.js';
import type { UTXO } from '../types/contracts.js';

// Custom chain for L2 (local Anvil) — same shape as PlasmaServiceUTXO's l2Chain.
const l2Chain = {
  id: 31337,
  name: 'Plasma L2',
  network: 'plasma-l2',
  nativeCurrency: {
    decimals: 18,
    name: 'Ether',
    symbol: 'ETH',
  },
  rpcUrls: {
    default: { http: [envConfig.L2_RPC_URL] },
    public: { http: [envConfig.L2_RPC_URL] },
  },
} as const;

interface SubmittedBlockEntry {
  blockNumber: number;
  cumulativeProduct: string; // hex-encoded bigint (mod r)
  utxoIds: Hex[];
}

export interface BlockCreationResultNguyen {
  blockNumber: string;
  transactionCount: number;
  l1TxHash: Hash;
  l2TxHash: Hash;
}

/**
 * Plasma Service for Jalur B (Nguyen pairing accumulator).
 *
 * Minimal integration on purpose (see docs/paper2-security-qa.md and the
 * approved plan): deposit -> transfer -> manual block submission -> witness
 * -> exit. No TPS runner, no gas calibration, no aggregated withdrawal —
 * those already exist for Jalur A and Jalur B's gas/proof-size numbers come
 * from test/AccumulatorBenchmark.t.sol instead.
 *
 * Unlike PlasmaServiceUTXO, block submission here is NOT automatic — the
 * pairing accumulator's value must be computed by this service (which holds
 * the secret `s`) and is only ever pushed on an explicit submitBlock() call.
 */
export class PlasmaServiceUTXONguyen {
  private readonly l1PublicClient: any;
  private readonly l2PublicClient: any;
  private readonly l1WalletClient: any;
  private readonly l2WalletClient: any;

  private readonly operatorAccount: ReturnType<typeof privateKeyToAccount>;
  private readonly l2OperatorAccount: ReturnType<typeof privateKeyToAccount>;

  private readonly accumulator: NguyenAccumulatorService;

  // UTXOs added to the accumulator since the last submitBlock() call.
  private pendingUtxoIds: Hex[] = [];

  private isCreatingBlock = false;

  // Tracks, per L1 block, the cumulativeProduct snapshot + utxoIds committed
  // — needed to reconstruct witnesses for historical blocks and to resolve
  // "which block was this utxoId committed in".
  private submittedBlocks: SubmittedBlockEntry[] = [];

  /**
   * Private — use PlasmaServiceUTXONguyen.create() instead. The L1 chain id
   * is resolved dynamically (not hardcoded to `sepolia`) so the exact same
   * code works whether ROOT_CHAIN_UTXO_NGUYEN_ADDRESS lives on real Sepolia
   * or a local Anvil instance used for testing — viem's wallet client
   * signs with whatever chain id the RPC actually reports, avoiding an
   * "invalid chain id for signer" mismatch against a hardcoded chain object.
   */
  private constructor(l1ChainId: number) {
    console.log('Initializing Plasma Service UTXO Nguyen (Jalur B)...');
    console.log('L1 RootChainUTXONguyen:', envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS);
    console.log('L2 PlasmaChainUTXONguyen:', envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS);

    this.operatorAccount = privateKeyToAccount(envConfig.OPERATOR_PRIVATE_KEY);
    this.l2OperatorAccount = privateKeyToAccount(envConfig.L2_OPERATOR_PRIVATE_KEY);

    const l1Chain = {
      id: l1ChainId,
      name: 'Jalur B L1',
      nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
      rpcUrls: { default: { http: [envConfig.SEPOLIA_RPC_URL] } },
    } as const;

    this.l1PublicClient = createPublicClient({
      chain: l1Chain,
      transport: http(envConfig.SEPOLIA_RPC_URL),
    });
    this.l1WalletClient = createWalletClient({
      account: this.operatorAccount,
      chain: l1Chain,
      transport: http(envConfig.SEPOLIA_RPC_URL),
    });

    this.l2PublicClient = createPublicClient({
      chain: l2Chain,
      transport: http(envConfig.L2_RPC_URL),
    });
    this.l2WalletClient = createWalletClient({
      account: this.l2OperatorAccount,
      chain: l2Chain,
      transport: http(envConfig.L2_RPC_URL),
    });

    // Restore the SAME secret `s` used to derive the srsG2S baked into the
    // deployed RootChainUTXONguyen at construction time — a fresh secret
    // would invalidate every witness relationship already on-chain.
    this.accumulator = new NguyenAccumulatorService(envConfig.NGUYEN_SECRET_S);

    this.startL1EventMonitoring();

    console.log('Plasma Service UTXO Nguyen initialized');
  }

  public static async create(): Promise<PlasmaServiceUTXONguyen> {
    if (!envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS || !envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS) {
      throw new Error(
        'Jalur B contract addresses not configured. Set ROOT_CHAIN_UTXO_NGUYEN_ADDRESS and PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS in .env'
      );
    }
    if (!envConfig.NGUYEN_SECRET_S) {
      throw new Error(
        'NGUYEN_SECRET_S not configured. Run generate-nguyen-setup before deploying/using Jalur B.'
      );
    }

    const probeClient = createPublicClient({ transport: http(envConfig.SEPOLIA_RPC_URL) });
    const l1ChainId = await probeClient.getChainId();

    return new PlasmaServiceUTXONguyen(l1ChainId);
  }

  private startL1EventMonitoring(): void {
    console.log('[Jalur B] Starting L1 event monitoring...');
    try {
      this.l1PublicClient.watchContractEvent({
        address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
        abi: rootChainUtxoNguyenAbi,
        eventName: 'DepositCreated',
        onLogs: async (logs: any[]) => {
          for (const log of logs) {
            try {
              const { utxoId, user, token, amount } = log.args as any;
              console.log(`[Jalur B][L1] DepositCreated: ${utxoId}`);
              await this.createL2DepositUtxo(utxoId, user, token, amount);
            } catch (error: any) {
              console.error('[Jalur B] Error processing DepositCreated:', error.message);
            }
          }
        },
      });
      console.log('[Jalur B] L1 event monitoring started');
    } catch (error: any) {
      console.error('[Jalur B] Error starting L1 monitoring:', error.message);
    }
  }

  /** Create deposit UTXO on L2 and add it to the accumulator. */
  public async createL2DepositUtxo(
    utxoId: Hex,
    user: Address,
    token: Address,
    amount: bigint
  ): Promise<{ txHash: Hash }> {
    const hash = await this.l2WalletClient.writeContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'createDepositUtxo',
      args: [utxoId, user, token, amount],
    } as any);
    await this.l2PublicClient.waitForTransactionReceipt({ hash });

    this.accumulator.add(utxoId);
    this.pendingUtxoIds.push(utxoId);

    console.log(`[Jalur B] L2 deposit UTXO created + accumulated: ${utxoId}`);
    return { txHash: hash };
  }

  /** Transfer UTXOs on L2 (Jalur B ledger). Mirrors PlasmaServiceUTXO.transferUtxo. */
  public async transferUtxo(
    from: Address,
    to: Address,
    token: Address,
    amount: bigint,
    signature: Hex
  ): Promise<{ txHash: Hash; outputUtxoIds: Hex[]; inputUtxoIds: Hex[] }> {
    const userUtxoIds = (await this.l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'getUserUtxos',
      args: [from],
    } as any)) as Hex[];

    const inputUtxoIds: Hex[] = [];
    let totalInput = 0n;

    for (const utxoId of userUtxoIds) {
      if (totalInput >= amount) break;
      const utxo = (await this.l2PublicClient.readContract({
        address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
        abi: plasmaChainUtxoNguyenAbi,
        functionName: 'utxos',
        args: [utxoId],
      } as any)) as [Hex, Address, Address, bigint, bigint, boolean, Hex];
      const [, , utxoToken, utxoAmount, , spent] = utxo;
      if (!spent && utxoToken.toLowerCase() === token.toLowerCase()) {
        inputUtxoIds.push(utxoId);
        totalInput += utxoAmount;
      }
    }

    if (totalInput < amount) {
      throw new Error(`Insufficient balance. Have: ${formatEther(totalInput)}, Need: ${formatEther(amount)}`);
    }

    const change = totalInput - amount;
    const outputOwners: Address[] = [to];
    const outputAmounts: bigint[] = [amount];
    if (change > 0n) {
      outputOwners.push(from);
      outputAmounts.push(change);
    }

    const hash = await this.l2WalletClient.writeContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'transferUtxo',
      args: [inputUtxoIds, outputOwners, outputAmounts, signature],
    } as any);

    const receipt = await this.l2PublicClient.waitForTransactionReceipt({ hash });
    if (receipt.status !== 'success' && receipt.status !== 1n) {
      throw new Error('Transfer transaction reverted on L2');
    }

    const createdLogs = parseEventLogs({
      abi: plasmaChainUtxoNguyenAbi,
      logs: receipt.logs,
      eventName: 'UtxoCreated',
    });
    const outputs = createdLogs.map((log: any) => ({
      utxoId: log.args.utxoId as Hex,
      owner: log.args.owner as Address,
      token: log.args.token as Address,
      amount: log.args.amount as bigint,
    }));
    const outputUtxoIds: Hex[] = outputs.map((o) => o.utxoId);

    for (const utxoId of outputUtxoIds) {
      this.accumulator.add(utxoId);
      this.pendingUtxoIds.push(utxoId);
    }

    // Mirror the spend to L1 for any input that has an L1 record (i.e. an
    // original deposit UTXO, not a previous transfer's L2-only output) — this
    // closes the double-exit gap: without it, startExit could still succeed
    // against a UTXO's now-stale L1 `spent == false` record even though it
    // was already spent here on L2. Best-effort: an input that only exists
    // on L2 (received via a prior transfer, no L1 record to sync) is skipped.
    for (const utxoId of inputUtxoIds) {
      try {
        await this.syncUtxoSpent(utxoId, hash);
      } catch (error: any) {
        console.warn(`[Jalur B] syncUtxoSpent skipped for ${utxoId}: ${error.message}`);
      }
    }

    // Register each output on L1 too — otherwise the recipient would have
    // no L1 record at all and could never startExit funds they received.
    for (const output of outputs) {
      try {
        await this.registerTransferUtxo(output.utxoId, output.owner, output.token, output.amount);
      } catch (error: any) {
        console.warn(`[Jalur B] registerTransferUtxo failed for ${output.utxoId}: ${error.message}`);
      }
    }

    return { txHash: hash, outputUtxoIds, inputUtxoIds };
  }

  /**
   * Submit the current accumulator commitment to L1 and advance the L2
   * block counter. Manual — no auto-timer (see class docs).
   */
  public async submitBlock(): Promise<BlockCreationResultNguyen> {
    if (this.isCreatingBlock) {
      throw new Error('Block creation already in progress');
    }
    if (this.pendingUtxoIds.length === 0) {
      throw new Error('No pending transactions to submit');
    }

    try {
      this.isCreatingBlock = true;

      const txCount = this.pendingUtxoIds.length;
      const accumulatorValue = this.accumulator.getValue();
      const cumulativeProduct = this.accumulator.getCumulativeProduct();

      const l1Hash = await this.l1WalletClient.writeContract({
        address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
        abi: rootChainUtxoNguyenAbi,
        functionName: 'submitBlock',
        args: [{ x: BigInt(accumulatorValue.x), y: BigInt(accumulatorValue.y) }, BigInt(txCount)],
      } as any);
      await this.l1PublicClient.waitForTransactionReceipt({ hash: l1Hash });

      const blockNumber = (await this.l1PublicClient.readContract({
        address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
        abi: rootChainUtxoNguyenAbi,
        functionName: 'currentPlasmaBlock',
      } as any)) as bigint;

      const l2Hash = await this.l2WalletClient.writeContract({
        address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
        abi: plasmaChainUtxoNguyenAbi,
        functionName: 'createBlock',
        args: [],
      } as any);
      await this.l2PublicClient.waitForTransactionReceipt({ hash: l2Hash });

      this.submittedBlocks.push({
        blockNumber: Number(blockNumber),
        cumulativeProduct: '0x' + cumulativeProduct.toString(16).padStart(64, '0'),
        utxoIds: [...this.pendingUtxoIds],
      });
      this.pendingUtxoIds = [];

      console.log(`[Jalur B] Block ${blockNumber} submitted (L1: ${l1Hash}, L2: ${l2Hash})`);

      return {
        blockNumber: blockNumber.toString(),
        transactionCount: txCount,
        l1TxHash: l1Hash,
        l2TxHash: l2Hash,
      };
    } finally {
      this.isCreatingBlock = false;
    }
  }

  /** Mark a UTXO spent on L1 (mirrors an L2 spend — see transferUtxo). */
  public async syncUtxoSpent(utxoId: Hex, spendingTxHash: Hex): Promise<Hash> {
    const hash = await this.l1WalletClient.writeContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'syncUtxoSpent',
      args: [utxoId, spendingTxHash],
    } as any);
    await this.l1PublicClient.waitForTransactionReceipt({ hash });
    return hash;
  }

  /** Register an L1 record for an L2 transfer output (see transferUtxo). */
  public async registerTransferUtxo(utxoId: Hex, user: Address, token: Address, amount: bigint): Promise<Hash> {
    const hash = await this.l1WalletClient.writeContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'registerTransferUtxo',
      args: [utxoId, user, token, amount],
    } as any);
    await this.l1PublicClient.waitForTransactionReceipt({ hash });
    return hash;
  }

  /** Generate a witness for `utxoId` against the block it was committed in. */
  public generateWitnessForBlock(utxoId: Hex, blockNumber: bigint): { x: Hex; y: Hex } {
    const entry = this.submittedBlocks.find((b) => b.blockNumber === Number(blockNumber));
    if (!entry) {
      throw new Error(`Block ${blockNumber} not tracked locally — cannot generate witness`);
    }
    if (!entry.utxoIds.includes(utxoId)) {
      throw new Error('Element not found in that block');
    }
    return this.accumulator.computeWitnessForCumulativeProduct(utxoId, BigInt(entry.cumulativeProduct));
  }

  /** Resolve which L1 block a given utxoId was committed in. */
  public getUtxoBlockNumber(utxoId: Hex): number | null {
    for (const entry of this.submittedBlocks) {
      if (entry.utxoIds.includes(utxoId)) return entry.blockNumber;
    }
    return null;
  }

  public async getCurrentBlock(): Promise<bigint> {
    return (await this.l1PublicClient.readContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'currentPlasmaBlock',
    } as any)) as bigint;
  }

  public async getUtxo(utxoId: Hex): Promise<UTXO | null> {
    const utxo = (await this.l1PublicClient.readContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'getUtxo',
      args: [utxoId],
    } as any)) as any;

    if (!utxo.utxoId || BigInt(utxo.utxoId) === 0n) return null;

    return {
      utxoId: utxo.utxoId,
      owner: utxo.owner,
      token: utxo.token,
      amount: utxo.amount,
      createdInBlock: utxo.createdInBlock,
      spent: utxo.spent,
      exited: utxo.exited,
    };
  }

  public async getUserUtxos(user: Address): Promise<Hex[]> {
    return (await this.l1PublicClient.readContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'getUserUtxos',
      args: [user],
    } as any)) as Hex[];
  }

  public async getUserBalance(user: Address, token: Address): Promise<string> {
    // RootChainUTXONguyen has no getUserBalance view — sum unexited/unspent
    // UTXOs client-side from getUserUtxos (small demo scale, fine).
    const utxoIds = await this.getUserUtxos(user);
    let total = 0n;
    for (const utxoId of utxoIds) {
      const utxo = await this.getUtxo(utxoId);
      if (utxo && !utxo.spent && !utxo.exited && utxo.token.toLowerCase() === token.toLowerCase()) {
        total += utxo.amount;
      }
    }
    return formatEther(total);
  }

  public async canExit(utxoId: Hex): Promise<{ canExit: boolean; reason: string }> {
    const [canExit, reason] = (await this.l1PublicClient.readContract({
      address: envConfig.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: rootChainUtxoNguyenAbi,
      functionName: 'canExit',
      args: [utxoId],
    } as any)) as [boolean, string];
    return { canExit, reason };
  }

  public getPendingCount(): number {
    return this.pendingUtxoIds.length;
  }

  public getAccumulatorSize(): number {
    return this.accumulator.size();
  }

  // ============ PERSISTENCE ============
  // NGUYEN_SECRET_S is intentionally never included — it only ever comes
  // from envConfig at construction (see class docs / trust model).

  public serialize(): SerializedPlasmaStateNguyen {
    return {
      pendingUtxoIds: this.pendingUtxoIds,
      submittedBlocks: this.submittedBlocks,
      accumulatorElements: this.accumulator.getElements(),
    };
  }

  public restore(state: SerializedPlasmaStateNguyen): boolean {
    try {
      this.pendingUtxoIds = (state.pendingUtxoIds || []) as Hex[];
      this.submittedBlocks = state.submittedBlocks || [];
      // Re-add elements to rebuild the in-memory Set + cumulativeProduct.
      // NOTE: this assumes accumulator.add() is idempotent-order-independent
      // in the sense that the persisted elements are replayed in original
      // insertion order (array preserves that), so cumulativeProduct ends up
      // identical to before the restart.
      for (const element of state.accumulatorElements || []) {
        this.accumulator.add(element as Hex);
      }
      console.log(`[PlasmaServiceUTXONguyen] Restored: ${this.accumulator.size()} accumulator elements`);
      return true;
    } catch (error) {
      console.error('[PlasmaServiceUTXONguyen] Error restoring state:', error);
      return false;
    }
  }

  public hasData(): boolean {
    return this.pendingUtxoIds.length > 0 || this.submittedBlocks.length > 0 || this.accumulator.size() > 0;
  }
}

export interface SerializedPlasmaStateNguyen {
  pendingUtxoIds: string[];
  submittedBlocks: SubmittedBlockEntry[];
  accumulatorElements: string[];
}

let plasmaServiceUtxoNguyenInstance: Promise<PlasmaServiceUTXONguyen> | null = null;

export function getPlasmaServiceUTXONguyen(): Promise<PlasmaServiceUTXONguyen> {
  if (!plasmaServiceUtxoNguyenInstance) {
    plasmaServiceUtxoNguyenInstance = PlasmaServiceUTXONguyen.create().catch((error) => {
      plasmaServiceUtxoNguyenInstance = null; // allow retry on next call
      throw error;
    });
  }
  return plasmaServiceUtxoNguyenInstance;
}

export default PlasmaServiceUTXONguyen;

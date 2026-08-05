/**
 * One-off latency benchmark for Jalur B's preventive-vs-reactive exit-mode
 * trade-off (docs/draft-paper2-outline.md section VII). NOT part of the
 * regular test suite — run manually against a throwaway local deployment,
 * once per mode, with all config passed via env vars (see below) so it never
 * touches the real backend/.env or the live Sepolia deployment.
 *
 * Required env vars (set by the caller, e.g. a shell script):
 *   SEPOLIA_RPC_URL, L2_RPC_URL     -> both point at the same throwaway Anvil
 *   OPERATOR_PRIVATE_KEY, L2_OPERATOR_PRIVATE_KEY
 *   ROOT_CHAIN_UTXO_NGUYEN_ADDRESS, PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS
 *   PLASMA_TOKEN_ADDRESS_NGUYEN, NGUYEN_SECRET_S
 *   NGUYEN_EXIT_MODE                -> 'preventive' | 'reactive'
 *   BENCH_SENDER_PRIVATE_KEY, BENCH_RECIPIENT_ADDRESS
 *   BENCH_TRANSFER_COUNT (default 20), BENCH_TRANSFER_AMOUNT_WEI (default 1e18)
 *
 * Prints a single JSON line to stdout: { mode, count, latenciesMs, ... }.
 */
import { createPublicClient, http, keccak256, encodePacked, formatEther, type Address, type Hex } from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import { envConfig } from '../config/env.js';
import { plasmaChainUtxoNguyenAbi } from '../config/abis.js';
import { PlasmaServiceUTXONguyen } from '../plasma/PlasmaServiceUTXONguyen.js';

function requireEnv(name: string): string {
  const v = process.env[name];
  if (!v) throw new Error(`Missing required env var ${name}`);
  return v;
}

async function main() {
  const mode = envConfig.NGUYEN_EXIT_MODE;
  const senderKey = requireEnv('BENCH_SENDER_PRIVATE_KEY') as Hex;
  const recipient = requireEnv('BENCH_RECIPIENT_ADDRESS') as Address;
  const count = parseInt(process.env.BENCH_TRANSFER_COUNT || '20', 10);
  const amount = BigInt(process.env.BENCH_TRANSFER_AMOUNT_WEI || '1000000000000000000');
  const token = envConfig.PLASMA_TOKEN_ADDRESS_NGUYEN!;

  const senderAccount = privateKeyToAccount(senderKey);

  const l2Chain = {
    id: 31337,
    name: 'bench-l2',
    nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
    rpcUrls: { default: { http: [envConfig.L2_RPC_URL] } },
  } as const;
  const l2PublicClient = createPublicClient({ chain: l2Chain, transport: http(envConfig.L2_RPC_URL) });

  console.error(`[bench] mode=${mode} sender=${senderAccount.address} recipient=${recipient}`);

  const service = await PlasmaServiceUTXONguyen.create();
  // Auto block submission and its L1 writes share the same operator wallet
  // nonce as syncUtxoSpent/challenges — decouple it so it can't stall a
  // timed transferUtxo call behind an unrelated queued submitBlock tx.
  service.stopAutoBlockSubmission();

  // service.getUserUtxos() reads L1 (RootChainUTXONguyen), not the L2
  // mirror — the deposit() call that funded this run already happened
  // (before this process existed), and viem's watchContractEvent only
  // observes events from the point the subscription starts, so the
  // service's own DepositCreated watcher will never see it. Mirror it onto
  // L2 directly instead of waiting on a watcher that can't fire for this.
  // getUserUtxos() returns ALL of this sender's L1 deposits, not just the one
  // meant for this run (the same sender may have an older deposit already
  // mirrored onto this L2 by a previous run against the same deployment) —
  // try each until one hasn't been processed yet, instead of assuming [0].
  const l1DepositUtxoIds = await service.getUserUtxos(senderAccount.address);
  if (l1DepositUtxoIds.length === 0) {
    throw new Error('No L1 deposit UTXO found for sender — deposit() must be called before running this script');
  }
  let depositUtxoId: Hex | null = null;
  for (const candidate of l1DepositUtxoIds) {
    const l1Utxo = await service.getUtxo(candidate);
    if (!l1Utxo) continue;
    try {
      await service.createL2DepositUtxo(candidate, senderAccount.address, l1Utxo.token, l1Utxo.amount);
      depositUtxoId = candidate;
      console.error(`[bench] mirrored deposit ${candidate} (${formatEther(l1Utxo.amount)} tokens) onto L2`);
      break;
    } catch (error: any) {
      console.error(`[bench] ${candidate} already processed on this L2, trying next candidate...`);
    }
  }
  if (!depositUtxoId) {
    throw new Error('All L1 deposits for this sender are already processed on L2 — make a new deposit() first');
  }

  const latenciesMs: number[] = [];

  for (let i = 0; i < count; i++) {
    const nonce = (await l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'nonces',
      args: [senderAccount.address],
    } as any)) as bigint;

    // Re-derive current inputs the same way PlasmaServiceUTXONguyen.transferUtxo
    // does (reading the L2 contract directly — service.getUserUtxos() reads
    // L1 instead, see the deposit-mirroring note above), so the signed
    // message matches exactly what it will compute.
    const userUtxoIds = (await l2PublicClient.readContract({
      address: envConfig.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS!,
      abi: plasmaChainUtxoNguyenAbi,
      functionName: 'getUserUtxos',
      args: [senderAccount.address],
    } as any)) as Hex[];
    const inputUtxoIds: Hex[] = [];
    let totalInput = 0n;
    for (const utxoId of userUtxoIds) {
      if (totalInput >= amount) break;
      const utxo = (await l2PublicClient.readContract({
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
      throw new Error(`[bench] ran out of balance at iteration ${i} (have ${formatEther(totalInput)})`);
    }
    const change = totalInput - amount;
    const outputOwners: Address[] = [recipient];
    const outputAmounts: bigint[] = [amount];
    if (change > 0n) {
      outputOwners.push(senderAccount.address);
      outputAmounts.push(change);
    }

    const messageHash = keccak256(
      encodePacked(['bytes32[]', 'address[]', 'uint256[]', 'uint256'], [inputUtxoIds, outputOwners, outputAmounts, nonce])
    );
    const signature = await senderAccount.signMessage({ message: { raw: messageHash } });

    const start = performance.now();
    await service.transferUtxo(senderAccount.address, recipient, token, amount, signature);
    const elapsed = performance.now() - start;
    latenciesMs.push(elapsed);
    console.error(`[bench] transfer ${i + 1}/${count}: ${elapsed.toFixed(1)}ms`);
  }

  service.stopAutoBlockSubmission();

  const sorted = [...latenciesMs].sort((a, b) => a - b);
  const sum = latenciesMs.reduce((a, b) => a + b, 0);
  const result = {
    mode,
    count,
    latenciesMs,
    minMs: sorted[0],
    maxMs: sorted[sorted.length - 1],
    avgMs: sum / latenciesMs.length,
    medianMs: sorted[Math.floor(sorted.length / 2)],
  };
  console.log(JSON.stringify(result));
  process.exit(0);
}

main().catch((error) => {
  console.error('[bench] FAILED:', error);
  process.exit(1);
});

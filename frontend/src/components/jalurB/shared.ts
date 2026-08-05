import { createPublicClient, http, keccak256, encodePacked, type Address, type Hex } from 'viem'
import PlasmaChainUTXONguyenABI from '../../abis/PlasmaChainUTXONguyen.json'

// Jalur B's L2 is a separate local Anvil instance (port 8645, same chain id
// 31337 as Jalur A's Anvil at 8545) — MetaMask can't register two networks
// with the same chain id, so reads/writes here always go through this
// standalone client instead of wagmi's wallet-connected L2 client.
export const L2_RPC_URL = (import.meta as any).env?.VITE_L2_RPC_URL || 'http://localhost:8645'

export const l2Chain = {
  id: 31337,
  name: 'Plasma L2 (Jalur B)',
  nativeCurrency: { decimals: 18, name: 'Ether', symbol: 'ETH' },
  rpcUrls: { default: { http: [L2_RPC_URL] } },
} as const

export const l2PublicClient = createPublicClient({ chain: l2Chain, transport: http(L2_RPC_URL) })

export const PREDEFINED_ACCOUNTS: { address: Address; label: string }[] = [
  { address: '0x62dc14Fe819A241e176ee6A813f51045d04A0cda', label: 'User A (0x62dc...)' },
  { address: '0xba4BAe28e13cD93396c6A19880d3453E1d0F6c76', label: 'User B (0xba4B...)' },
]

// Matches RootChainUTXONguyen.EXIT_PERIOD (7 minutes, testing config).
export const EXIT_PERIOD_SECONDS = 7 * 60

/**
 * Sign and relay an L2 transfer through the operator (used for regular sends
 * AND, with `to === connectedAddress`, as a consolidation step for
 * amount-based withdrawal — see JalurBWithdraw). Input selection MUST match
 * PlasmaServiceUTXONguyen.transferUtxo exactly: greedy-fill over
 * getUnspentUtxos() in its own (insertion) order, no sorting — the backend
 * re-derives inputUtxoIds independently and verifies the signature against
 * ITS OWN selection, so a different order here signs a message the backend
 * never actually submits, and the transfer reverts with "Invalid signature".
 */
export async function relaySignedTransfer(params: {
  config: { PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS: string; PLASMA_TOKEN_ADDRESS: string }
  connectedAddress: Address
  walletClient: { signMessage: (args: { message: { raw: Hex } }) => Promise<Hex> }
  to: Address
  amount: bigint
  backendUrl: string
}): Promise<{ outputUtxoIds: Hex[]; inputUtxoIds: Hex[] }> {
  const { config, connectedAddress, walletClient, to, amount, backendUrl } = params
  const token = config.PLASMA_TOKEN_ADDRESS as Address

  const unspentIds = (await l2PublicClient.readContract({
    address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
    abi: PlasmaChainUTXONguyenABI,
    functionName: 'getUnspentUtxos',
    args: [connectedAddress],
  } as any)) as Hex[]

  const inputUtxoIds: Hex[] = []
  let totalInput = 0n
  for (const utxoId of unspentIds) {
    if (totalInput >= amount) break
    const u = (await l2PublicClient.readContract({
      address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
      abi: PlasmaChainUTXONguyenABI,
      functionName: 'getUtxo',
      args: [utxoId],
    } as any)) as any
    if ((u.token as Address).toLowerCase() === token.toLowerCase()) {
      inputUtxoIds.push(utxoId)
      totalInput += u.amount as bigint
    }
  }

  if (totalInput < amount) {
    throw new Error(`Insufficient L2 balance. Have: ${totalInput}, Need: ${amount}`)
  }

  const change = totalInput - amount
  const outputOwners: Address[] = [to]
  const outputAmounts: bigint[] = [amount]
  if (change > 0n) {
    outputOwners.push(connectedAddress)
    outputAmounts.push(change)
  }

  const nonce = (await l2PublicClient.readContract({
    address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
    abi: PlasmaChainUTXONguyenABI,
    functionName: 'nonces',
    args: [connectedAddress],
  } as any)) as bigint

  const messageHash = keccak256(
    encodePacked(['bytes32[]', 'address[]', 'uint256[]', 'uint256'], [inputUtxoIds, outputOwners, outputAmounts, nonce])
  )
  const signature = await walletClient.signMessage({ message: { raw: messageHash } })

  const res = await fetch(`${backendUrl}/api/nguyen/transfer`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ from: connectedAddress, to, token, amount: amount.toString(), signature }),
  })
  const data = await res.json()
  if (!data.success) throw new Error(data.error || 'Transfer failed')

  return { outputUtxoIds: data.outputUtxoIds ?? [], inputUtxoIds: data.inputUtxoIds ?? inputUtxoIds }
}

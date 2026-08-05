import { sepolia } from 'wagmi/chains'
import { defineChain, http } from 'viem'
import { getDefaultConfig } from '@rainbow-me/rainbowkit'

// Without this, wagmi/viem falls back to a public rate-limited RPC
// (thirdweb.com) for Sepolia reads, which 429s under normal use.
const SEPOLIA_RPC_URL = (import.meta as any).env?.VITE_SEPOLIA_RPC_URL || sepolia.rpcUrls.default.http[0]

export const plasmaL2 = defineChain({
  id: 31337,
  name: 'Plasma L2',
  nativeCurrency: {
    decimals: 18,
    name: 'Ether',
    symbol: 'ETH',
  },
  rpcUrls: {
    default: { http: ['http://localhost:8545'] },
  },
})

export const config = getDefaultConfig({
  appName: 'Plasma ECC Dashboard',
  projectId: 'plasma-ecc-dashboard',
  chains: [sepolia, plasmaL2],
  transports: {
    [sepolia.id]: http(SEPOLIA_RPC_URL),
  },
})

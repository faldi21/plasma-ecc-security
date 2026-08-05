import { useState, useEffect } from 'react'
import { usePublicClient, useAccount } from 'wagmi'
import { useQuery } from '@tanstack/react-query'
import { formatEther, type Address, type Hex } from 'viem'
import { sepolia } from 'wagmi/chains'
import { cn } from '../../utils'
import { getNguyenContractConfig, type NguyenContractConfig } from '../../utils/config'
import PlasmaChainUTXONguyenABI from '../../abis/PlasmaChainUTXONguyen.json'
import RootChainUTXONguyenABI from '../../abis/RootChainUTXONguyen.json'
import PlasmaTokenABI from '../../abis/PlasmaToken.json'
import { RefreshCw, Layers, Database, Loader2, Coins } from 'lucide-react'
import { l2PublicClient, PREDEFINED_ACCOUNTS } from './shared'

interface UTXO {
  utxoId: Hex
  amount: bigint
  spent: boolean
}

interface UserBalance {
  address: string
  l2Balance: bigint
  utxoCount: number
  utxos: UTXO[]
}

export function JalurBBalances() {
  const { address: connectedAddress } = useAccount()
  const [showL1, setShowL1] = useState(false)
  const [showUtxoDetails, setShowUtxoDetails] = useState<string | null>(null)
  const [config, setConfig] = useState<NguyenContractConfig | null>(null)
  const [configError, setConfigError] = useState<string | null>(null)

  const l1Client = usePublicClient({ chainId: sepolia.id })

  const addresses: Address[] = connectedAddress
    ? [connectedAddress, ...PREDEFINED_ACCOUNTS.map((a) => a.address).filter((a) => a.toLowerCase() !== connectedAddress.toLowerCase())]
    : PREDEFINED_ACCOUNTS.map((a) => a.address)

  useEffect(() => {
    getNguyenContractConfig().then(setConfig).catch((e) => setConfigError(e.message))
  }, [])

  const { data: l2EthBalances, refetch: refetchL2Eth } = useQuery({
    queryKey: ['jalurb-l2-eth-balances', addresses],
    queryFn: async () => Promise.all(addresses.map((addr) => l2PublicClient.getBalance({ address: addr }))),
    refetchInterval: 3000,
  })

  const { data: utxoBalances, refetch: refetchUtxo } = useQuery({
    queryKey: ['jalurb-utxo-balances', addresses, config?.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS, config?.PLASMA_TOKEN_ADDRESS],
    queryFn: async (): Promise<UserBalance[]> => {
      if (!config) return []
      return Promise.all(addresses.map(async (addr): Promise<UserBalance> => {
        try {
          const [balance, unspentIds] = await Promise.all([
            l2PublicClient.readContract({
              address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
              abi: PlasmaChainUTXONguyenABI,
              functionName: 'getUserBalance',
              args: [addr, config.PLASMA_TOKEN_ADDRESS as Address],
            } as any) as Promise<bigint>,
            l2PublicClient.readContract({
              address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
              abi: PlasmaChainUTXONguyenABI,
              functionName: 'getUnspentUtxos',
              args: [addr],
            } as any) as Promise<Hex[]>,
          ])

          const utxos: UTXO[] = await Promise.all(unspentIds.map(async (utxoId) => {
            const u = (await l2PublicClient.readContract({
              address: config.PLASMA_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
              abi: PlasmaChainUTXONguyenABI,
              functionName: 'getUtxo',
              args: [utxoId],
            } as any)) as any
            return { utxoId, amount: u.amount as bigint, spent: u.spent as boolean }
          }))

          return { address: addr, l2Balance: balance, utxoCount: unspentIds.length, utxos }
        } catch (e) {
          console.warn(`Failed to fetch Jalur B balance for ${addr}:`, e)
          return { address: addr, l2Balance: 0n, utxoCount: 0, utxos: [] }
        }
      }))
    },
    refetchInterval: 4000,
    enabled: !!config,
  })

  const { data: l1Balances, isFetching: isLoadingL1, refetch: fetchL1 } = useQuery({
    queryKey: ['jalurb-l1-balances', addresses, config],
    queryFn: async () => {
      if (!l1Client || !config) return null
      return Promise.all(addresses.map(async (addr) => {
        const eth = await l1Client.getBalance({ address: addr })
        let token = 0n
        try {
          token = (await l1Client.readContract({
            address: config.PLASMA_TOKEN_ADDRESS as Address,
            abi: PlasmaTokenABI.abi as any,
            functionName: 'balanceOf',
            args: [addr],
          })) as bigint
        } catch (e) {
          console.warn('Failed to fetch L1 token balance', e)
        }
        let depositCount = 0
        try {
          const utxoIds = (await l1Client.readContract({
            address: config.ROOT_CHAIN_UTXO_NGUYEN_ADDRESS as Address,
            abi: RootChainUTXONguyenABI,
            functionName: 'getUserUtxos',
            args: [addr],
          } as any)) as Hex[]
          depositCount = utxoIds.length
        } catch (e) {
          console.warn('Failed to fetch L1 UTXOs', e)
        }
        return { eth, token, depositCount }
      }))
    },
    enabled: false,
  })

  const handleShowL1 = () => {
    if (!showL1) {
      setShowL1(true)
      fetchL1()
    } else {
      setShowL1(false)
    }
  }

  const handleRefresh = () => {
    refetchL2Eth()
    refetchUtxo()
    if (showL1) fetchL1()
  }

  const formatBalance = (val: bigint | undefined) => {
    if (val === undefined) return '-'
    return Number(formatEther(val)).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
  }

  const toggleUtxoDetails = (address: string) => {
    setShowUtxoDetails(showUtxoDetails === address ? null : address)
  }

  if (configError) {
    return (
      <div className="flex flex-col items-center justify-center p-12 text-center space-y-4 bg-white/5 rounded-xl border border-white/10">
        <h3 className="text-xl font-semibold">Jalur B Not Available</h3>
        <p className="text-gray-400 max-w-md">{configError}</p>
      </div>
    )
  }

  return (
    <div className="w-full max-w-6xl mx-auto space-y-6">
      <div className="flex items-center justify-between">
        <h2 className="text-2xl font-bold bg-gradient-to-r from-fuchsia-400 to-purple-500 bg-clip-text text-transparent flex items-center gap-2">
          <Database className="w-6 h-6 text-fuchsia-400" />
          Jalur B — UTXO Balance Monitor
        </h2>

        <div className="flex gap-3">
          <button
            onClick={handleShowL1}
            className={cn(
              'px-4 py-2 rounded-lg text-sm font-medium transition-all duration-200 flex items-center gap-2',
              showL1 ? 'bg-purple-500/20 text-purple-300 border border-purple-500/50' : 'bg-white/5 text-gray-400 hover:bg-white/10 border border-white/10'
            )}
          >
            <Layers className="w-4 h-4" />
            {showL1 ? 'Hide L1 Info' : 'Show L1 Info'}
          </button>
          <button
            onClick={handleRefresh}
            className="p-2 rounded-lg bg-white/5 text-gray-400 hover:bg-white/10 border border-white/10 transition-all"
            title="Refresh"
          >
            <RefreshCw className={cn('w-5 h-5', isLoadingL1 && 'animate-spin')} />
          </button>
        </div>
      </div>

      {!config ? (
        <div className="flex items-center justify-center p-12 gap-2 text-gray-400">
          <Loader2 className="w-5 h-5 animate-spin" /> Loading configuration...
        </div>
      ) : (
        <div className="rounded-xl border border-white/10 bg-black/40 backdrop-blur-xl overflow-hidden shadow-2xl">
          <div className="overflow-x-auto">
            <table className="w-full text-left border-collapse">
              <thead>
                <tr className="border-b border-white/10 bg-white/5">
                  <th className="p-4 font-medium text-gray-400">Address</th>
                  <th className="p-4 font-medium text-fuchsia-400">L2 ETH</th>
                  <th className="p-4 font-medium text-fuchsia-400">L2 PLASMA</th>
                  <th className="p-4 font-medium text-fuchsia-400">UTXOs</th>
                  {showL1 && (
                    <>
                      <th className="p-4 font-medium text-purple-400 border-l border-white/10">
                        <div className="flex items-center gap-2">
                          L1 ETH (Sepolia)
                          {isLoadingL1 && <Loader2 className="w-3 h-3 animate-spin" />}
                        </div>
                      </th>
                      <th className="p-4 font-medium text-purple-400">L1 PLASMA</th>
                      <th className="p-4 font-medium text-purple-400">L1 Deposits</th>
                    </>
                  )}
                </tr>
              </thead>
              <tbody className="divide-y divide-white/5">
                {addresses.map((address, idx) => {
                  const l2Eth = l2EthBalances?.[idx]
                  const userUtxo = utxoBalances?.find((u) => u.address.toLowerCase() === address.toLowerCase())
                  const l2Token = userUtxo?.l2Balance || 0n
                  const utxoCount = userUtxo?.utxoCount || 0
                  const l1Data = l1Balances?.[idx]
                  const isConnectedAddress = connectedAddress?.toLowerCase() === address.toLowerCase()
                  const isExpanded = showUtxoDetails === address

                  return (
                    <>
                      <tr
                        key={address}
                        className={cn(
                          'transition-colors group cursor-pointer',
                          isConnectedAddress
                            ? 'bg-gradient-to-r from-fuchsia-500/20 to-purple-500/20 hover:from-fuchsia-500/30 hover:to-purple-500/30 border-l-2 border-fuchsia-400'
                            : 'hover:bg-white/5'
                        )}
                        onClick={() => utxoCount > 0 && toggleUtxoDetails(address)}
                      >
                        <td className={cn('p-4 font-mono text-sm flex items-center gap-2', isConnectedAddress ? 'text-fuchsia-300 font-semibold' : 'text-gray-300')}>
                          <div
                            className={cn(
                              'w-8 h-8 rounded-full flex items-center justify-center text-xs transition-colors',
                              isConnectedAddress ? 'bg-fuchsia-500/40 text-fuchsia-300' : 'bg-gradient-to-br from-fuchsia-500/20 to-purple-500/20 text-gray-400 group-hover:text-white'
                            )}
                          >
                            {isConnectedAddress && <span className="text-lg">✓</span>}
                            {!isConnectedAddress && idx + 1}
                          </div>
                          <span className="opacity-70 group-hover:opacity-100 transition-opacity">
                            {address.slice(0, 6)}...{address.slice(-4)}
                            {isConnectedAddress && <span className="ml-2 text-xs text-fuchsia-400">(You)</span>}
                          </span>
                        </td>

                        <td className={cn('p-4 font-mono text-sm', isConnectedAddress && 'text-fuchsia-300 font-semibold')}>{formatBalance(l2Eth)}</td>
                        <td className={cn('p-4 font-mono text-sm', isConnectedAddress && 'text-fuchsia-300 font-semibold')}>{formatBalance(l2Token)}</td>
                        <td className={cn('p-4 font-mono text-sm', isConnectedAddress ? 'text-fuchsia-300 font-semibold' : 'text-gray-400')}>
                          <div className="flex items-center gap-2">
                            <Coins className="w-4 h-4 text-yellow-500" />
                            <span>{utxoCount}</span>
                            {utxoCount > 0 && <span className="text-xs text-gray-500">{isExpanded ? '▲' : '▼'}</span>}
                          </div>
                        </td>

                        {showL1 && (
                          <>
                            <td className={cn('p-4 font-mono text-sm border-l border-white/10', isConnectedAddress ? 'text-fuchsia-300 font-semibold' : 'text-gray-400')}>
                              {isLoadingL1 && !l1Data ? '...' : formatBalance(l1Data?.eth)}
                            </td>
                            <td className={cn('p-4 font-mono text-sm', isConnectedAddress ? 'text-fuchsia-300 font-semibold' : 'text-gray-400')}>
                              {isLoadingL1 && !l1Data ? '...' : formatBalance(l1Data?.token)}
                            </td>
                            <td className={cn('p-4 font-mono text-sm', isConnectedAddress ? 'text-fuchsia-300 font-semibold' : 'text-gray-400')}>
                              {isLoadingL1 && !l1Data ? '...' : l1Data?.depositCount ?? '-'}
                            </td>
                          </>
                        )}
                      </tr>

                      {isExpanded && userUtxo && userUtxo.utxos.length > 0 && (
                        <tr key={`${address}-details`} className="bg-black/60">
                          <td colSpan={showL1 ? 7 : 4} className="p-4">
                            <div className="space-y-2">
                              <div className="text-xs font-medium text-gray-400 mb-3">L2 UTXO Details:</div>
                              <div className="grid gap-2">
                                {userUtxo.utxos.map((utxo) => (
                                  <div key={utxo.utxoId} className="p-3 rounded-lg bg-white/5 border border-white/10 flex justify-between items-center">
                                    <div className="flex items-center gap-3">
                                      <div className="w-2 h-2 rounded-full bg-green-500" />
                                      <span className="font-mono text-xs text-gray-400">
                                        {utxo.utxoId.slice(0, 10)}...{utxo.utxoId.slice(-8)}
                                      </span>
                                    </div>
                                    <span className="font-mono text-sm font-medium text-green-400">{formatEther(utxo.amount)} PLASMA</span>
                                  </div>
                                ))}
                              </div>
                            </div>
                          </td>
                        </tr>
                      )}
                    </>
                  )
                })}
              </tbody>
            </table>
          </div>
        </div>
      )}

      <div className="text-center text-xs text-gray-500">
        Jalur B (pairing/Nguyen accumulator) • L2: Anvil :8645 • L1: Sepolia • Click row to expand UTXOs
      </div>
    </div>
  )
}

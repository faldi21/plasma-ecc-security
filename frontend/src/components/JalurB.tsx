import { useState } from 'react'
import { cn } from '../utils'
import { LayoutDashboard, Send, ArrowDownCircle, ArrowUpCircle } from 'lucide-react'
import { JalurBBalances } from './jalurB/JalurBBalances'
import { JalurBDeposit } from './jalurB/JalurBDeposit'
import { JalurBTransfer } from './jalurB/JalurBTransfer'
import { JalurBWithdraw } from './jalurB/JalurBWithdraw'

type JalurBTab = 'balances' | 'deposit' | 'transfer' | 'withdraw'

export function JalurB() {
  const [tab, setTab] = useState<JalurBTab>('balances')

  const tabs: { key: JalurBTab; label: string; icon: React.ReactNode }[] = [
    { key: 'balances', label: 'Balances', icon: <LayoutDashboard className="w-4 h-4" /> },
    { key: 'deposit', label: 'Deposit', icon: <ArrowDownCircle className="w-4 h-4" /> },
    { key: 'transfer', label: 'Transfer', icon: <Send className="w-4 h-4" /> },
    { key: 'withdraw', label: 'Withdraw', icon: <ArrowUpCircle className="w-4 h-4" /> },
  ]

  return (
    <div className="w-full space-y-6">
      <div className="max-w-2xl mx-auto p-4 rounded-xl bg-purple-500/10 border border-purple-500/20 text-sm text-purple-300">
        Jalur B — pairing (Nguyen) accumulator. L1: Sepolia, L2: local Anvil (:8645). Deposit and withdraw are direct L1
        transactions; transfer is signed by you and relayed by the operator to L2.
      </div>

      <div className="flex justify-center">
        <div className="flex gap-2 p-1 bg-white/5 rounded-xl border border-white/10 w-fit">
          {tabs.map((t) => (
            <button
              key={t.key}
              onClick={() => setTab(t.key)}
              className={cn(
                'px-5 py-2 rounded-lg text-sm font-medium transition-all flex items-center gap-2',
                tab === t.key ? 'bg-fuchsia-600 text-white shadow-lg' : 'text-gray-400 hover:text-white hover:bg-white/5'
              )}
            >
              {t.icon}
              {t.label}
            </button>
          ))}
        </div>
      </div>

      {tab === 'balances' && <JalurBBalances />}
      {tab === 'deposit' && <JalurBDeposit />}
      {tab === 'transfer' && <JalurBTransfer />}
      {tab === 'withdraw' && <JalurBWithdraw />}
    </div>
  )
}

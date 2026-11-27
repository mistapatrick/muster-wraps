'use client'

import { PageTitle } from '@/components/ui'
import IssueList from '@/components/IssueList'
import KitchenTabs from '@/components/KitchenTabs'

export default function KitchenIssuesPage() {
  return (
    <>
      <KitchenTabs />
      <div className="max-w-xl">
        <PageTitle title="Received from the Store" hint="Check each item against what you were given. Tap All received, or Something is short and say what." />
        <IssueList canConfirm />
      </div>
    </>
  )
}

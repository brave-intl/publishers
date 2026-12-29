'use client';

import { useSearchParams } from 'next/navigation';
import { Suspense } from 'react';
import RejectTransfer from './RejectTransfer';

function RejectTransferFromLink() {
  const params = useSearchParams();
  return <RejectTransfer channel={params.get('channel') || ''} token={params.get('token') || ''} />;
}

export default function RejectTransferPage() {
  return (
    <Suspense>
      <RejectTransferFromLink />
    </Suspense>
  );
}

'use client';

import { useTranslations } from 'next-intl';
import { useEffect, useState } from 'react';
import { apiRequest } from '@/lib/api';
import Nav from '@/components/landingShared/Nav';
import SwoopBottom from '@/assets/swoop-bottom';
import styles from '@/styles/LandingPages.module.css';

export default function RejectTransfer({ channel, token }) {
  const t = useTranslations();
  const [status, setStatus] = useState('loading');
  const [channelName, setChannelName] = useState('');

  useEffect(() => {
    document.title = t('rejectTransfer.pageTitle');
  }, [t]);

  async function getChannelInfo() {
    // Read-only; this also sets the CSRF cookie the POST below needs.
    const res = await apiRequest(`channels/${channel}/tokens/${token}/reject_transfer`, 'GET')
    if (res.errors) {
      setStatus('error');
    } else {
      setChannelName(res.channel_name);
      setStatus('ready');
    }
  }

  function isValidLink() {
    return (
      typeof channel === 'string' &&
        /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(channel) &&
        typeof token === 'string' &&
        /^[0-9a-f]{64}$/.test(token)
    );
  }

  useEffect(() => {
    if (!isValidLink()) {
      setStatus('invalid');
      return;
    }
    setStatus('loading');
    getChannelInfo();
  }, [channel, token]);

  async function reject() {
    if (!isValidLink()) {
      setStatus('invalid');
      return;
    }
    setStatus('submitting');
    try {
      const res = await apiRequest(`channels/${channel}/tokens/${token}/reject_transfer`, 'POST');
      if (res.errors) {
        setStatus('error');
      } else {
        setStatus('rejected');
      }
    } catch (err) {
      setStatus(err.response?.status === 404 ? 'invalid' : 'error');
    }
  }

  let heading;
  let body;
  if (status === 'invalid') {
    body = t('rejectTransfer.invalid');
  } else if (status === 'rejected') {
    heading = t('rejectTransfer.successTitle', { channelName });
    body = t('rejectTransfer.successBody', { channelName });
  } else if (status !== 'loading') {
    heading = t('rejectTransfer.title', { channelName });
    body = t('rejectTransfer.body', { channelName });
  }

  const showRejectButton = ['ready', 'submitting'].includes(status);

  return (
    <div className={styles['landing-wrapper']}>
      <Nav />
      <div className={`${styles['gradient-background']} ${styles['box']} h-lvh flex-col`}>
        <div role='main' className={`${styles['box']} ${styles['sign-container']}`}>
          <div className={`${styles['box']} flex-center mt-[80px] max-w-[540px] flex-col`}>
            {heading && <h2 className={`${styles['sign-title']} m-[12px]`}>{heading}</h2>}
            {body && <p className='mb-[50px] text-center text-[18px] text-white/80'>{body}</p>}
            {status === 'error' && (
              <p role='alert' className='mb-[24px] text-center text-red-300'>
                {t('rejectTransfer.error')}
              </p>
            )}
            {showRejectButton ? (
              <button
                type='button'
                className={`self-center ${styles['primary-button']}`}
                onClick={reject}
                disabled={status === 'submitting'}
              >
                {t('rejectTransfer.button')}
              </button>
            ) : (
              status !== 'loading' && (
                <a href='/publishers/home' className={`self-center ${styles['primary-button']}`}>
                  {t('rejectTransfer.goHome')}
                </a>
              )
            )}
          </div>
        </div>
        <div className={`absolute bottom-[-2px] z-0 w-full ${styles['fade']}`}>
          <SwoopBottom />
        </div>
      </div>
    </div>
  );
}

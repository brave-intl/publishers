'use client';

import Alert from '@brave/leo/react/alert';
import Button from '@brave/leo/react/button';
import ProgressRing from '@brave/leo/react/progressRing';
import Dropdown from '@brave/leo/react/dropdown';
import Icon from '@brave/leo/react/icon';
import Input from '@brave/leo/react/input';
import Link from '@brave/leo/react/link';
import Hr from '@brave/leo/react/hr';
import Dialog from '@brave/leo/react/dialog';

import { useTranslations } from 'next-intl';
import { useSearchParams } from 'next/navigation';
import { useRouter } from 'next/navigation';
import { useEffect, useState, useRef } from 'react';

import { apiRequest } from '@/lib/api';

import Card from '@/components/Card';
import Container from '@/components/Container';
import Toast from '@/components/Toast';
import Preview from './preview/preview';
import PublicUrlConfirmationModal from './PublicUrlConfirmationModal';
import EmptyChannelCard from '../home/channels/EmptyChannelCard';
import styles from '@/styles/ContributionBanner.module.css';

export default function ContributionPage() {
  const [isLoading, setIsLoading] = useState(true);
  const [channel, setChannel] = useState({});
  const [channelList, setChannelList] = useState([]);
  const [title, setTitle] = useState('');
  const [publicName, setPublicName] = useState('');
  const [publicIdentifier, setPublicIdentifier] = useState('');
  const [description, setDescription] = useState('');
  const [socialLinks, setSocialLinks] = useState({});
  const [logoUrl, setLogoUrl] = useState('');
  const [coverUrl, setCoverUrl] = useState('');
  const [toastMessage, setToastMessage] = useState('');
  const [previewModalOpen, setPreviewModalOpen] = useState(false);
  const [noChannels, setNoChannels] = useState(false);
  const [publicNameError, setPublicNameError] = useState('');
  const [saveError, setSaveError] = useState('');
  const [isPublicUrlModalOpen, setIsPublicUrlModalOpen] = useState(false);
  const [tempPublicUrl, setTempPublicUrl] = useState('');
  const [cooldownDays, setCooldownDays] = useState(0);
  const logoInputRef = useRef(null);
  const coverInputRef = useRef(null);

  const channelCategories = [
    'twitter',
    'youtube',
    'twitch',
    'reddit',
    'vimeo',
  ];
  const searchParams = useSearchParams();
  const channelId = searchParams.get('channel');
  const [currentDomain, setCurrentDomain] = useState('');
  const t = useTranslations();
  const router = useRouter();

  useEffect(() => {
    fetchChannelList();
    setCurrentDomain(window.location.origin);
  }, []);

  async function fetchChannelList() {
    const res = await apiRequest(`contribution_page`);
    setChannelList(res);
    if (res.length > 0) {
      await fetchChannelData({ value: channelId || res[0].id });
    } else {
      setNoChannels(true);
      setIsLoading(false);
    }
  }

  async function fetchChannelData({ value }) {
    setIsLoading(true);
    const channelData = await apiRequest(`contribution_page/${value}`);
    setChannel(channelData);
    await updateChannelAttributes(channelData);
    setIsLoading(false);
  }

  async function updateChannelAttributes(channelData) {
    const bannerDetails = channelData.site_banner.read_only_react_property;
    setTitle(bannerDetails.title);
    setPublicName(channelData.public_name);
    setPublicIdentifier(channelData.public_identifier);
    setDescription(bannerDetails.description);
    setSocialLinks(bannerDetails.socialLinks);
    setLogoUrl(bannerDetails.logoUrl);
    setCoverUrl(bannerDetails.backgroundUrl);
    setCooldownDays(findCooldownDays(channelData.public_name_changed_at));
  }

  function channelType(channelObj) {
    return channelObj.details_type
      .split('ChannelDetails')
      .join('')
      .toLowerCase();
  }

  function channelDisplay(type) {
    return t(`contribution_pages.channel_names.${type}`);
  }

  function findCooldownDays(dateStr) {
    // parsInt of null returns NaN
    if (parseInt(dateStr) >= 0) {
      const date = new Date(dateStr);
      const today = new Date();
      const diffInMs = today - date;
      const diffInDays = diffInMs / (1000 * 60 * 60 * 24);
      return 60 - diffInDays;
    } else {
      return 0;
    }
  }

  function channelIconType(channelType) {
    if (channelType === 'site') {
      return (
        <Icon
          className='color-interactive inline-block align-top'
          name='globe'
          forceColor={true}
        />
      );
    } else if (channelType === 'twitter') {
      return (
        <Icon
          className='inline-block align-top'
          name='social-x'
          forceColor={true}
        />
      );
    } else {
      return (
        <Icon
          className='inline-block align-top'
          name={`social-${channelType}`}
          forceColor={true}
        />
      );
    }
  }

  async function updateAttribute(body) {
    setSaveError('');
    setToastMessage(t('contribution_pages.saving_toast'));
    const res = await apiRequest(
      `contribution_page/${channel.id}`,
      'PATCH',
      body,
    );
    if (res.errors) {
      setToastMessage('');
      const error = res.errors[0];
      // Upload rejections and generic failures arrive as a message string; model validation errors as { field: [messages] }.
      if (typeof error === 'string') {
        setSaveError(error);
      } else if (error?.public_name) {
        setPublicNameError(error.public_name.join(', '));
      } else if (error) {
        setSaveError(Object.values(error).flat().join(', '));
      }
    } else {
      setChannel(res);
      await updateChannelAttributes(res);
    }
  }

  async function savePublicUrl() {
    setIsPublicUrlModalOpen(false);
    if (tempPublicUrl.length < 3 || tempPublicUrl.length > 32) {
      setPublicNameError('must be between 3 and 32 characters in length');
    } else if (!tempPublicUrl.match(/^[a-zA-Z0-9 _-]+$/).length) {
      setPublicNameError(
        'must only contain letters, numbers, dashes, and underscores',
      );
    } else {
      setPublicNameError('');
      await updateAttribute({ publicName: tempPublicUrl });
    }
  }

  function closeModal() {
    setTempPublicUrl('');
    setIsPublicUrlModalOpen(false);
  }

  async function saveTitle(e) {
    await updateAttribute({ title: e.value });
  }

  async function saveDescription(e) {
    if (e.target.value !== description) {
      await updateAttribute({ description: e.target.value });
    }
  }

  async function updateSocial(category, value) {
    const patchData = {};
    patchData[category] = value;
    await updateAttribute({ socialLinks: patchData });
  }

  async function readData(file) {
    let reader = new FileReader();
    reader.readAsDataURL(file.files[0]);
    return new Promise(
      (resolve) =>
        (reader.onloadend = function () {
          resolve(reader.result);
        }),
    );
  }

  async function addLogo(e) {
    const logoData = await readData(event.target);
    await updateAttribute({ logo: logoData });
  }

  const triggerLogoInput = () => {
    logoInputRef.current.click(); // Trigger the hidden file input on mobile
  };

  async function addCover(e) {
    const coverData = await readData(event.target);
    await updateAttribute({ cover: coverData });
  }

  const triggerCoverInput = () => {
    coverInputRef.current.click();
  };

  async function deleteImage(type) {
    if (
      (type === 'logo' && logoUrl.length) ||
      (type === 'cover' && coverUrl.length)
    ) {
      setToastMessage(t('contribution_pages.saving_toast'));
      const res = await apiRequest(
        `contribution_page/${channel.id}/destroy_attachment`,
        'DELETE',
        { [type]: true },
      );
      setChannel(res);
      await updateChannelAttributes(res);
    }
  }

  function renderSocialLinks(category, socialLinks) {
    const options = channelList.filter((c) => channelType(c) === category);
    const noOptions = options.length === 0;

    return (
      <div className={`${styles['social-link-wrapper']}`} key={category}>
        <div>
          <div className='small-semibold inline pl-0.5'>
            {channelDisplay(category)}
          </div>
          {noOptions && (
            <Link
              className='small-semibold inline pl-0.5'
              href={`/publishers/home?addChannelModal=true`}
            >
              {t('contribution_pages.add_account')}
            </Link>
          )}
        </div>
        <Dropdown
          placeholder={
            noOptions
              ? t('contribution_pages.add_account_msg', {
                  social: channelDisplay(category),
                })
              : t('contribution_pages.select_account')
          }
          disabled={noOptions}
          value={socialLinks[category] || undefined}
          onChange={({ value }) => updateSocial(category, value)}
          className='mt-0.5 w-full'
          size='normal'
        >
          <div
            slot='left-icon'
            className={`${noOptions ? styles['social-link-icon'] : ''}`}
          >
            {channelIconType(category, !(noOptions || !socialLinks[category]))}
          </div>
          <div slot='value'>
            {(socialLinks[category] &&
              socialLinks[category].replace('https://', '')) ||
              ''}
          </div>
          {options.map((opt) => {
            return (
              <leo-option key={opt.id} value={opt.details.url}>
                <div className='py-1'>
                  {opt.details.url.replace('https://', '')}
                </div>
              </leo-option>
            );
          })}
          {socialLinks[category] && (
            <leo-option key='clear' value=''>
              <div className='py-1'>{t('contribution_pages.clear_social')}</div>
            </leo-option>
          )}
          {/* When there are no options, nala dropdowns are about 4 pixels shorter, which looks weird */}
          {noOptions && <leo-option key='placeholder' value=''></leo-option>}
        </Dropdown>
      </div>
    );
  }

  if (isLoading) {
    return (
      <main className='main transition-colors'>
        <Container>
          <div className='mx-auto max-w-(--breakpoint-lg)'>
            <Card>
              <div className='flex grow basis-full items-center justify-center'>
                <ProgressRing />
              </div>
            </Card>
          </div>
        </Container>
      </main>
    );
  } else if (noChannels) {
    return (
      <main className='main transition-colors'>
        <Container>
          <div className='mx-auto max-w-(--breakpoint-lg)'>
            <EmptyChannelCard
              addChannel={() =>
                router.push('/publishers/home?addChannelModal=true')
              }
            />
          </div>
        </Container>
      </main>
    );
  } else {
    return (
      <main className='main transition-colors'>
        <Container>
          <div className='mx-auto max-w-(--breakpoint-lg)'>
            <Card>
              <div className='headings-display-2 py-4'>
                {t('contribution_pages.page_header')}
              </div>

              <Dropdown
                size='normal'
                value={channel.id}
                className='w-full pb-5 md:w-1/2'
                onChange={fetchChannelData}
              >
                <div slot='left-icon'>
                  {channelIconType(channelType(channel))}
                </div>
                <div slot='value'>{channel.details.publication_title}</div>
                {channelList.map(function (channelName) {
                  return (
                    <leo-option
                      className='py-0'
                      key={channelName.id}
                      value={channelName.id}
                    >
                      {channelIconType(channelType(channelName))}
                      <div className='inline-block px-1 align-top'>
                        {channelName.details.publication_title}
                      </div>
                    </leo-option>
                  );
                })}
              </Dropdown>

              <h2 className='pb-2'>{t('contribution_pages.channel_header')}</h2>
              <div className='small-semibold pb-0.5 pl-0.5'>
                {t('contribution_pages.sharable_url')}
              </div>
              <Input
                size='normal'
                value={publicName || publicIdentifier}
                onChange={(e) => {
                  setIsPublicUrlModalOpen(true);
                  setTempPublicUrl(e.value);
                }}
                className={`inline-block w-full pb-3 md:w-1/2`}
                showErrors={publicNameError.length}
                disabled={cooldownDays > 0}
              >
                <span
                  slot='left-icon'
                  className={`${styles['public-url-input']} color-tertiary`}
                >{`${currentDomain}/c/`}</span>
                <span slot='errors'>{publicNameError}</span>
              </Input>
              <div className='color-tertiary pb-3'>
                {cooldownDays > 0 &&
                  t('contribution_pages.cooldown_warning', {
                    days: Math.floor(cooldownDays),
                  })}
                {t('contribution_pages.public_url_note')}
                <Link
                  target='_blank'
                  rel='noreferrer'
                  href='https://support.brave.com/hc/en-us/articles/33646848629901-Creators-Custom-URLs-for-Contribution-Pages'
                >
                  {t('contribution_pages.public_url_link')}
                </Link>
                {t('contribution_pages.public_url_note_2')}
              </div>

              {saveError && <Alert className='mb-2'>{saveError}</Alert>}
              <div className='small-semibold pb-0.5 pl-0.5'>
                {t('contribution_pages.avatar_cover_image')}
              </div>
              <div className='relative mb-3 hidden md:block'>
                <div
                  style={{ '--cover-url': `url('${coverUrl}')` }}
                  className={`${styles['cover-container']}`}
                ></div>
                <div className={`${styles['cover-edit-container']}`}>
                  <label
                    htmlFor='cover-upload'
                    className={`${styles['logo-upload-btn']}`}
                  >
                    <Icon name='camera' />
                  </label>
                  <input
                    className='hidden'
                    type='file'
                    accept='image/png, image/jpeg, image/webp'
                    id='cover-upload'
                    onChange={addCover}
                  />
                  <div
                    className={`ml-1 ${styles['logo-upload-btn']}`}
                    onClick={() => deleteImage('cover')}
                  >
                    <Icon name='close' />
                  </div>
                </div>
                <div className={`${styles['logo-upload-container']}`}>
                  <div
                    style={{ '--logo-url': `url('${logoUrl}')` }}
                    className={`${styles['logo-container']}`}
                  ></div>
                  <div className={`${styles['logo-edit-container']}`}>
                    <label
                      htmlFor='logo-upload'
                      className={`${styles['logo-upload-btn']}`}
                    >
                      <Icon name='camera' />
                    </label>
                    <input
                      className='hidden'
                      type='file'
                      accept='image/png, image/jpeg, image/webp'
                      id='logo-upload'
                      onChange={addLogo}
                    />
                    <div
                      className={`ml-1 ${styles['logo-upload-btn']}`}
                      onClick={() => deleteImage('logo')}
                    >
                      <Icon name='close' />
                    </div>
                  </div>
                </div>
              </div>

              <div className='small-semibold pb-0.5 pl-0.5'>
                {t('contribution_pages.channel_name')}
              </div>
              <Input
                value={title}
                onChange={saveTitle}
                className='inline-block w-full md:w-1/2'
              />
              <div className='small-semibold mt-3 pb-0.5 pl-0.5'>
                {t('contribution_pages.bio')}
              </div>
              <div className='mb-5 flex'>
                <textarea
                  name='description'
                  onBlur={saveDescription}
                  className={`${styles['bio-textarea']}`}
                  defaultValue={description}
                  rows='5'
                />
              </div>

              <div className='md:hidden'>
                <div className='small-semibold mt-3 pb-0.5 pl-0.5'>
                  {t('contribution_pages.profile')}
                </div>
                <div className='flex items-center justify-normal justify-items-start'>
                  <div
                    style={{ '--logo-url': `url('${logoUrl}')` }}
                    className={`${styles['logo-container-mobile']}`}
                  ></div>
                  <Button
                    kind='outline'
                    className='grow-0'
                    onClick={triggerLogoInput}
                  >
                    {t('shared.change')}
                  </Button>
                  <input
                    className='hidden'
                    type='file'
                    accept='image/png, image/jpeg, image/webp'
                    ref={logoInputRef}
                    onChange={addLogo}
                  />
                  <Button
                    kind='plain-faint'
                    className={`ml-1 grow-0`}
                    onClick={() => deleteImage('logo')}
                  >
                    {t('shared.remove')}
                  </Button>
                </div>
                <div className='small-semibold mt-3 pb-0.5 pl-0.5'>
                  {t('contribution_pages.cover')}
                </div>
                <div
                  style={{ '--cover-url': `url('${coverUrl}')` }}
                  className={`${styles['cover-container-mobile']}`}
                ></div>
                <Button onClick={triggerCoverInput} kind='outline'>
                  {t('shared.change')}
                </Button>
                <input
                  className='hidden'
                  type='file'
                  accept='image/png, image/jpeg, image/webp'
                  ref={coverInputRef}
                  onChange={addCover}
                />
                <Button
                  kind='plain-faint'
                  className={`ml-1`}
                  onClick={() => deleteImage('cover')}
                >
                  {t('shared.remove')}
                </Button>
              </div>

              <h2 className='mb-3 pt-5'>
                {t('contribution_pages.show_social_links')}
              </h2>
              <div className='grid grid-cols-1 items-start gap-2 lg:grid-cols-2'>
                {channelCategories.map((category) =>
                  renderSocialLinks(category, socialLinks),
                )}
              </div>
              <div className='color-tertiary py-3'>
                {t('contribution_pages.social_link_note')}
              </div>
              <Hr />
              <Button
                className='px-3 pt-5'
                onClick={() => setPreviewModalOpen(true)}
              >
                {t('contribution_pages.preview_btn')}
              </Button>
            </Card>
          </div>
        </Container>
        {toastMessage && (
          <Toast message={toastMessage} onClose={() => setToastMessage('')} />
        )}
        <Dialog
          isOpen={previewModalOpen}
          onClose={() => setPreviewModalOpen(false)}
          showClose={true}
          className={`${styles['preview-modal']}`}
        >
          <Preview channel={channel} isOpen={previewModalOpen} />
        </Dialog>
        <Dialog
          isOpen={isPublicUrlModalOpen}
          onClose={closeModal}
          showClose={true}
        >
          <PublicUrlConfirmationModal
            close={closeModal}
            save={savePublicUrl}
            oldUrl={publicName || publicIdentifier}
            newUrl={tempPublicUrl}
            baseUrl={`${currentDomain}/c/`}
          />
        </Dialog>
      </main>
    );
  }
}

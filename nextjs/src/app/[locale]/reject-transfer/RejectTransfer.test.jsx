import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import axios from 'axios';
import { navigation } from '@/lib/api';
import RejectTransfer from './RejectTransfer';

jest.mock('axios');
jest.mock('@/components/landingShared/Nav', () => () => null);
jest.mock('@/assets/swoop-bottom', () => () => null);

// next-intl is ESM-only, which this Jest setup can't load; resolve keys against the real messages instead.
jest.mock('next-intl', () => {
  const messages = jest.requireActual('@/messages/en.json');
  const t = (key, values = {}) =>
    key
      .split('.')
      .reduce((node, part) => node[part], messages)
      .replace(/\{(\w+)\}/g, (_match, name) => values[name]);
  return { useTranslations: () => t };
});

const CHANNEL = '123e4567-e89b-12d3-a456-426614174000';
const TOKEN = 'a'.repeat(64);
const API_URL = `/api/nextv1/channels/${CHANNEL}/tokens/${TOKEN}/reject_transfer`;

function renderPage(props = { channel: CHANNEL, token: TOKEN }) {
  return render(<RejectTransfer {...props} />);
}

// apiRequest reads err.response.data.errors, so error fixtures need a data object.
function httpError(status) {
  return { response: { status, data: { errors: `HTTP ${status}` } } };
}

beforeEach(() => {
  axios.mockReset();
  jest.spyOn(navigation, 'redirectTo').mockImplementation(() => {});
});

afterEach(() => {
  jest.restoreAllMocks();
});

test('loading the page only makes a read-only GET', async () => {
  axios.mockResolvedValueOnce({ data: { channel_name: 'example.com' } });

  renderPage();

  expect(await screen.findByText('Reject the example.com channel transfer?')).toBeInTheDocument();
  expect(axios).toHaveBeenCalledTimes(1);
  expect(axios).toHaveBeenCalledWith(expect.objectContaining({ method: 'GET', url: API_URL }));
});

test('the transfer is rejected only after the owner presses the button', async () => {
  axios.mockResolvedValueOnce({ data: { channel_name: 'example.com' } });
  axios.mockResolvedValueOnce({ data: {} });
  renderPage();

  fireEvent.click(await screen.findByRole('button', { name: 'Reject transfer' }));

  expect(await screen.findByText('The example.com channel transfer has been canceled')).toBeInTheDocument();
  expect(axios).toHaveBeenLastCalledWith(
    expect.objectContaining({ method: 'POST', url: API_URL }),
  );
  expect(axios.defaults).toEqual(
    expect.objectContaining({
      withCredentials: true,
      xsrfCookieName: 'CSRF-TOKEN',
      xsrfHeaderName: 'X-CSRF-Token',
    }),
  );
  expect(screen.queryByRole('button', { name: 'Reject transfer' })).not.toBeInTheDocument();
});

test.each([
  ['a path traversal channel', { channel: '../publishers/x', token: TOKEN }],
  ['a malformed channel', { channel: 'x', token: TOKEN }],
  ['a path traversal token', { channel: CHANNEL, token: `../../publishers/${CHANNEL}` }],
  ['a short token', { channel: CHANNEL, token: 'abc' }],
  ['missing params', { channel: '', token: '' }],
])('%s is shown as invalid without calling the API', async (_label, props) => {
  renderPage(props);

  expect(await screen.findByText('This link is invalid or has expired.')).toBeInTheDocument();
  expect(axios).not.toHaveBeenCalled();
  expect(screen.queryByRole('button')).not.toBeInTheDocument();
});

test('an expired or unknown token redirects to the 404 page', async () => {
  axios.mockRejectedValueOnce(httpError(404));

  renderPage();

  await waitFor(() => expect(navigation.redirectTo).toHaveBeenCalledWith('/404'));
  expect(axios).toHaveBeenCalledTimes(1);
  expect(axios).toHaveBeenCalledWith(expect.objectContaining({ method: 'GET', url: API_URL }));
});

test('a failed rejection keeps the button so the owner can retry', async () => {
  jest.spyOn(console, 'log').mockImplementation(() => {});
  axios.mockResolvedValueOnce({ data: { channel_name: 'example.com' } });
  axios.mockRejectedValueOnce(httpError(500));
  renderPage();

  fireEvent.click(await screen.findByRole('button', { name: 'Reject transfer' }));

  expect(await screen.findByRole('alert')).toHaveTextContent('The transfer could not be rejected. Please try again.');
  await waitFor(() => expect(screen.getByRole('button', { name: 'Reject transfer' })).toBeEnabled());
});

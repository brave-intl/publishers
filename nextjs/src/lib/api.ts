import axios from 'axios';

// Exported so tests can observe redirects; jsdom's window.location can't be stubbed.
export const navigation = {
  redirectTo(url: string) {
    window.location.replace(url);
  },
};

export async function apiRequest(
  path: string,
  method: string = 'GET',
  data?: unknown,
  apiVersion: string = 'v1',
) {
  axios.defaults.xsrfCookieName = 'CSRF-TOKEN';
  axios.defaults.xsrfHeaderName = 'X-CSRF-Token';
  axios.defaults.withCredentials = true;

  try {
    const url = `/api/next${apiVersion}/${path}`;
    const response = await axios({ method, url, data });
    return response.data;
  } catch (err) {
    // all response codes that aren't 200s or 300s get sent here
    // Imperatively navigate to Unauthorized page on 403
    if (
      (err.response && err.response.status === 403) ||
      err.response.status === 422
    ) {
      navigation.redirectTo('/log-in');
    } else if (err.response && err.response.status === 404) {
      navigation.redirectTo('/404');
    } else if (err.response && err.response.status === 302) {
      err.response.data &&
        err.response.data.location &&
        navigation.redirectTo(err.response.data.location);
    } else {
      console.log(err);
    }

    return { errors: [err.response.data.errors] };
  }
}

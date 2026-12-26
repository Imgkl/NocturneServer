import { useEffect, useState } from 'react';

export type Page = 'moods' | 'films' | 'settings';
export type Route = { page: Page; arg: string };

// `#moods/ha-ha-ha`, `#films`, `#settings`. Nothing means the moods.
function read(): Route {
  const [page, ...rest] = location.hash.replace(/^#/, '').split('/');
  const arg = decodeURIComponent(rest.join('/'));
  return page === 'films' || page === 'settings' ? { page, arg } : { page: 'moods', arg };
}

export function useRoute(): Route {
  const [route, setRoute] = useState(read);
  useEffect(() => {
    // On a phone, going back to the list of moods lands where it was left.
    history.scrollRestoration = 'manual';
    const isHome = () => read().page === 'moods' && !read().arg;
    let home = 0;
    const scrolled = () => {
      if (isHome()) home = window.scrollY;
    };
    const f = () => {
      setRoute(read());
      const y = isHome() ? home : 0;
      requestAnimationFrame(() => window.scrollTo(0, y));
    };
    window.addEventListener('scroll', scrolled, { passive: true });
    window.addEventListener('hashchange', f);
    return () => {
      window.removeEventListener('scroll', scrolled);
      window.removeEventListener('hashchange', f);
    };
  }, []);
  return route;
}

export const href = (page: Page, arg = '') => `#${page}${arg ? `/${encodeURIComponent(arg)}` : ''}`;
export const go = (page: Page, arg = '') => {
  location.hash = href(page, arg);
};

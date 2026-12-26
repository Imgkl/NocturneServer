import { useEffect, useState } from 'react';
import { ArrowLeft, Search } from 'lucide-react';
import { cn } from '../lib/cn';

// The bar on phones. Over a mood's light it starts clear, and takes the mood's name once that has scrolled away.
export function TopBar({ title, clear, onSearch }: { title: string; clear: boolean; onSearch: () => void }) {
  const [past, setPast] = useState(false);
  useEffect(() => {
    const f = () => setPast(window.scrollY > (clear ? 150 : 40));
    f();
    window.addEventListener('scroll', f, { passive: true });
    return () => window.removeEventListener('scroll', f);
  }, [clear, title]);
  return (
    <div className={cn('fixed inset-x-0 top-0 z-40 flex items-center gap-1 px-2 pt-[env(safe-area-inset-top)] transition-colors duration-200 lg:hidden', past ? 'border-b border-line bg-bg/90 backdrop-blur-lg' : 'border-b border-transparent', !past && !clear && 'bg-bg')}>
      <a href="#moods" aria-label="All moods" className="flex h-14 min-w-11 items-center gap-2 px-3 text-[15px] font-medium">
        <ArrowLeft size={19} />
        {!past && 'All moods'}
      </a>
      <span aria-hidden className={cn('min-w-0 flex-1 truncate text-[16px] font-semibold tracking-[-0.3px] transition-opacity duration-200', past ? 'opacity-100' : 'opacity-0')}>
        {title}
      </span>
      <button type="button" onClick={onSearch} aria-label="Find a film or mood" className="grid h-14 w-12 place-items-center cursor-pointer">
        <Search size={19} />
      </button>
    </div>
  );
}

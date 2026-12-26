import { cn } from '../lib/cn';
import { wallCls } from './Wall';

export const Blank = ({ className }: { className: string }) => <span aria-hidden className={cn('block animate-pulse rounded-md bg-canvas', className)} />;

// The wall before its films are known.
export function BlankWall({ n = 10 }: { n?: number }) {
  return (
    <div role="status" aria-label="Loading films" className={wallCls}>
      {Array.from({ length: n }, (_, i) => (
        <div key={i}>
          <Blank className="aspect-[2/3] w-full" />
          <Blank className="mt-3 h-3.5 w-3/4" />
          <Blank className="mt-2 h-3 w-full" />
        </div>
      ))}
    </div>
  );
}

// The whole page before anything is known, in the shape it will have.
export function BlankPage({ home }: { home: boolean }) {
  return (
    <div className="lg:grid lg:h-dvh lg:grid-cols-[264px_minmax(0,1fr)]">
      <div className={cn('space-y-3 px-5 pt-5 lg:border-r lg:border-line', !home && 'max-lg:hidden')}>
        <p className="mb-8 text-[15px] font-semibold">Nocturne</p>
        {Array.from({ length: 12 }, (_, i) => (
          <Blank key={i} className="h-[66px] lg:h-5" />
        ))}
      </div>
      <div className={cn('overflow-hidden px-5 pt-24 lg:px-7 lg:pt-28', home && 'max-lg:hidden')}>
        <Blank className="mb-14 h-9 max-w-[420px] lg:mb-20" />
        <BlankWall />
      </div>
    </div>
  );
}

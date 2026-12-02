import { Search, X } from 'lucide-react';

interface LocalSearchInputProps {
  value: string;
  onChange: (value: string) => void;
  placeholder?: string;
}

export default function LocalSearchInput({
  value,
  onChange,
  placeholder = 'Filter tracks...',
}: LocalSearchInputProps) {
  return (
    <div className="relative max-w-sm w-full">
      <Search
        size={16}
        className="absolute left-3.5 top-1/2 -translate-y-1/2 text-neutral-400 pointer-events-none"
      />
      <input
        type="text"
        value={value}
        onChange={(e) => onChange(e.target.value)}
        placeholder={placeholder}
        className="w-full bg-neutral-900/90 text-white placeholder-neutral-500 pl-9 pr-8 py-2 rounded-full border border-white/10 focus:outline-none focus:ring-2 focus:ring-brand/60 text-sm"
      />
      {value && (
        <button
          type="button"
          onClick={() => onChange('')}
          aria-label="Clear filter"
          className="absolute right-2.5 top-1/2 -translate-y-1/2 text-neutral-400 hover:text-white"
        >
          <X size={14} />
        </button>
      )}
    </div>
  );
}

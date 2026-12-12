import { escapeHtml } from './format';

export interface SelectOption {
  value: string;
  label: string;
  disabled?: boolean;
}

export interface SelectTriggerProps {
  id: string;
  options: SelectOption[];
  value: string;
  open: boolean;
  disabled?: boolean;
  ariaLabel?: string;
  ariaLabelledBy?: string;
  className?: string;
  placeholder?: string;
}

export interface SelectMenuProps {
  id: string;
  options: SelectOption[];
  value: string;
  activeIndex: number;
  ariaLabel?: string;
  ariaLabelledBy?: string;
}

export interface RectLike {
  left: number;
  top: number;
  right: number;
  bottom: number;
  width: number;
  height: number;
}

export interface ViewportSize {
  width: number;
  height: number;
}

export interface DropdownPlacement {
  direction: 'up' | 'down';
  left: number;
  top: number | null;
  bottom: number | null;
  width: number;
  maxHeight: number;
}

export interface DropdownPlacementOptions {
  gapPx?: number;
  marginPx?: number;
  minWidthPx?: number;
  preferredWidthPx?: number;
  maxWidthPx?: number;
  preferredMaxHeightPx?: number;
  estimatedContentHeightPx?: number;
}

const SELECT_CHEVRON_SVG = `<svg class="aum-select-chevron" width="10" height="10" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2.5 4.5L6 8l3.5-3.5"/></svg>`;
const SELECT_CHECK_SVG = `<svg class="aum-select-check" width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 8.5l3.2 3.2L13 4.8"/></svg>`;

export function getSelectListboxId(selectId: string): string {
  return `aum-select-listbox-${selectId}`;
}

export function getSelectOptionId(selectId: string, index: number): string {
  return `aum-select-opt-${selectId}-${index}`;
}

export function findSelectedOptionIndex(
  options: readonly SelectOption[],
  value: string,
): number {
  const exact = options.findIndex((opt) => opt.value === value && !opt.disabled);
  if (exact >= 0) {
    return exact;
  }
  const anyMatch = options.findIndex((opt) => opt.value === value);
  if (anyMatch >= 0) {
    return anyMatch;
  }
  return options.findIndex((opt) => !opt.disabled);
}

export function resolveNextSelectIndex(
  options: readonly SelectOption[],
  currentIndex: number,
  key: 'ArrowDown' | 'ArrowUp' | 'Home' | 'End' | 'PageDown' | 'PageUp',
  pageStep = 8,
): number {
  const count = options.length;
  if (count === 0) {
    return -1;
  }
  const enabledIndices: number[] = [];
  for (let i = 0; i < count; i += 1) {
    if (!options[i]?.disabled) {
      enabledIndices.push(i);
    }
  }
  if (enabledIndices.length === 0) {
    return -1;
  }

  const first = enabledIndices[0]!;
  const last = enabledIndices[enabledIndices.length - 1]!;

  if (key === 'Home') {
    return first;
  }
  if (key === 'End') {
    return last;
  }

  let enabledPos = enabledIndices.indexOf(currentIndex);
  if (enabledPos === -1) {
    if (key === 'ArrowUp' || key === 'PageUp') {
      let nextPos = enabledIndices.length - 1;
      for (let i = enabledIndices.length - 1; i >= 0; i -= 1) {
        if (enabledIndices[i]! < currentIndex) {
          nextPos = i;
          break;
        }
      }
      return enabledIndices[nextPos]!;
    }
    let nextPos = 0;
    for (let i = 0; i < enabledIndices.length; i += 1) {
      if (enabledIndices[i]! > currentIndex) {
        nextPos = i;
        break;
      }
    }
    return enabledIndices[nextPos]!;
  }

  const delta =
    key === 'ArrowDown'
      ? 1
      : key === 'ArrowUp'
        ? -1
        : key === 'PageDown'
          ? Math.max(1, pageStep)
          : -Math.max(1, pageStep);
  const targetPos = Math.max(
    0,
    Math.min(enabledIndices.length - 1, enabledPos + delta),
  );
  return enabledIndices[targetPos]!;
}

export function computeDropdownPlacement(
  anchor: RectLike,
  viewport: ViewportSize,
  options: DropdownPlacementOptions = {},
): DropdownPlacement {
  const gapPx = options.gapPx ?? 6;
  const marginPx = options.marginPx ?? 8;
  const minWidthPx = options.minWidthPx ?? 132;
  const preferredWidthPx = options.preferredWidthPx ?? 0;
  const maxWidthPx = options.maxWidthPx ?? 240;
  const preferredMaxHeightPx = options.preferredMaxHeightPx ?? 260;
  const estimatedContentHeightPx =
    options.estimatedContentHeightPx ?? preferredMaxHeightPx;

  const vw = Math.max(120, Math.round(viewport.width));
  const vh = Math.max(120, Math.round(viewport.height));

  const maxAllowedWidth = Math.max(80, vw - marginPx * 2);
  const desiredWidth = Math.min(
    maxWidthPx,
    Math.max(anchor.width, minWidthPx, preferredWidthPx),
  );
  const width = Math.round(Math.min(maxAllowedWidth, desiredWidth));

  const left = Math.round(
    Math.max(marginPx, Math.min(vw - marginPx - width, anchor.left)),
  );

  const spaceAbove = Math.max(0, Math.floor(anchor.top - gapPx - marginPx));
  const spaceBelow = Math.max(
    0,
    Math.floor(vh - anchor.bottom - gapPx - marginPx),
  );
  const neededHeight = Math.min(preferredMaxHeightPx, estimatedContentHeightPx);

  const direction: 'up' | 'down' =
    spaceAbove >= neededHeight || spaceAbove >= spaceBelow ? 'up' : 'down';

  const availableSpace = direction === 'up' ? spaceAbove : spaceBelow;
  const maxHeight = Math.max(
    64,
    Math.min(preferredMaxHeightPx, Math.max(availableSpace, 64)),
  );

  if (direction === 'up') {
    const rawBottom = Math.round(vh - anchor.top + gapPx);
    const maxBottom = Math.max(marginPx, vh - marginPx - maxHeight);
    const bottom = Math.max(marginPx, Math.min(maxBottom, rawBottom));
    return {
      direction,
      left,
      top: null,
      bottom,
      width,
      maxHeight,
    };
  }

  const rawTop = Math.round(anchor.bottom + gapPx);
  const maxTop = Math.max(marginPx, vh - marginPx - maxHeight);
  const top = Math.max(marginPx, Math.min(maxTop, rawTop));
  return {
    direction,
    left,
    top,
    bottom: null,
    width,
    maxHeight,
  };
}

export function renderSelectTrigger(props: SelectTriggerProps): string {
  const selected = props.options.find((opt) => opt.value === props.value);
  const label = selected?.label ?? props.placeholder ?? props.options[0]?.label ?? '';
  const listboxId = getSelectListboxId(props.id);
  const classes = [
    'aum-select-trigger',
    props.className ?? '',
    props.open ? 'is-open' : '',
  ]
    .filter(Boolean)
    .join(' ');
  const ariaLabelledByAttr = props.ariaLabelledBy
    ? ` aria-labelledby="${escapeHtml(props.ariaLabelledBy)}"`
    : '';
  const ariaLabelAttr =
    !props.ariaLabelledBy && props.ariaLabel
      ? ` aria-label="${escapeHtml(props.ariaLabel)}"`
      : '';

  return `<button type="button" class="${escapeHtml(classes)}" role="combobox" aria-haspopup="listbox" aria-expanded="${
    props.open ? 'true' : 'false'
  }" aria-controls="${escapeHtml(listboxId)}"${ariaLabelAttr}${ariaLabelledByAttr} data-action="toggle-select" data-select-id="${escapeHtml(
    props.id,
  )}" data-select-trigger="${escapeHtml(props.id)}" data-select-value="${escapeHtml(
    props.value,
  )}" title="${escapeHtml(label)}"${props.disabled ? ' disabled' : ''}>
    <span class="aum-select-value truncate">${escapeHtml(label)}</span>
    ${SELECT_CHEVRON_SVG}
  </button>`;
}

export function renderSelectMenu(props: SelectMenuProps): string {
  const listboxId = getSelectListboxId(props.id);
  const safeActiveIndex =
    props.activeIndex >= 0 && props.activeIndex < props.options.length
      ? props.activeIndex
      : findSelectedOptionIndex(props.options, props.value);
  const activeOptionId =
    safeActiveIndex >= 0 ? getSelectOptionId(props.id, safeActiveIndex) : '';
  const ariaLabelledByAttr = props.ariaLabelledBy
    ? ` aria-labelledby="${escapeHtml(props.ariaLabelledBy)}"`
    : '';
  const ariaLabelAttr =
    !props.ariaLabelledBy && props.ariaLabel
      ? ` aria-label="${escapeHtml(props.ariaLabel)}"`
      : '';
  const activeDescAttr = activeOptionId
    ? ` aria-activedescendant="${escapeHtml(activeOptionId)}"`
    : '';

  const rowsHtml = props.options
    .map((opt, idx) => {
      const isSelected = opt.value === props.value;
      const isActive = idx === safeActiveIndex;
      const optionId = getSelectOptionId(props.id, idx);
      const cls = [
        'aum-select-option',
        isSelected ? 'is-selected' : '',
        isActive ? 'is-active' : '',
        opt.disabled ? 'is-disabled' : '',
      ]
        .filter(Boolean)
        .join(' ');
      return `<button type="button" id="${escapeHtml(optionId)}" class="${cls}" role="option" aria-selected="${
        isSelected ? 'true' : 'false'
      }" tabindex="-1" data-select-option-idx="${idx}" data-select-option-value="${escapeHtml(
        opt.value,
      )}"${opt.disabled ? ' disabled' : ''}>
        <span class="aum-select-option-label truncate">${escapeHtml(opt.label)}</span>
        ${isSelected ? SELECT_CHECK_SVG : ''}
      </button>`;
    })
    .join('');

  return `<div class="aum-select-menu" id="${escapeHtml(listboxId)}" role="listbox" tabindex="-1"${ariaLabelAttr}${ariaLabelledByAttr}${activeDescAttr} data-select-menu="${escapeHtml(
    props.id,
  )}">
    <div class="aum-select-list" data-select-list>${rowsHtml}</div>
  </div>`;
}

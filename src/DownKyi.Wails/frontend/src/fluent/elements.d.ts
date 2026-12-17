export interface FluentToggleElement extends HTMLElement {
  checked: boolean
  disabled?: boolean
}

export interface FluentTextInputElement extends HTMLElement {
  value: string
  disabled?: boolean
  placeholder?: string
  type?: string
  autocomplete?: string
  spellcheck: boolean
  control?: HTMLInputElement
}

export interface FluentOptionElement extends HTMLElement {
  value: string
  selected: boolean
  disabled?: boolean
  text: string
}

export interface FluentListboxElement extends HTMLElement {
  options?: FluentOptionElement[]
  enabledOptions?: FluentOptionElement[]
  selectedOptions?: FluentOptionElement[]
  selectedIndex: number
  selectOption(index?: number): void
  showPopover(): void
  hidePopover(): void
  togglePopover(force?: boolean): boolean
}

export interface FluentDropdownElement extends HTMLElement {
  open: boolean
  disabled?: boolean
  value: string | null
  activeIndex: number
  selectedIndex: number
  readonly options: FluentOptionElement[]
  readonly enabledOptions: FluentOptionElement[]
  readonly selectedOptions: FluentOptionElement[]
  readonly displayValue: string
  control?: HTMLButtonElement | HTMLInputElement
  listbox?: FluentListboxElement
  selectOption(index?: number, shouldEmit?: boolean): void
}

declare global {
  interface HTMLElementTagNameMap {
    'fluent-switch': FluentToggleElement
    'fluent-checkbox': FluentToggleElement
    'fluent-text-input': FluentTextInputElement
    'fluent-dropdown': FluentDropdownElement
    'fluent-listbox': FluentListboxElement
    'fluent-option': FluentOptionElement
  }
}

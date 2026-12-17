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

declare global {
  interface HTMLElementTagNameMap {
    'fluent-switch': FluentToggleElement
    'fluent-checkbox': FluentToggleElement
    'fluent-text-input': FluentTextInputElement
  }
}

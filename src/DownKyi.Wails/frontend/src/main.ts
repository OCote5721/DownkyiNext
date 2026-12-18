import { createApp } from 'vue'

const entry = new URLSearchParams(location.search).has('tray')
  ? import('./components/TrayMenu.vue')
  : import('./App.vue')
void entry.then(({ default: root }) => createApp(root).mount('#app'))

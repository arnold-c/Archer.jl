<!--
  Plays a terminal recording (an asciicast) with asciinema-player:

    <AsciinemaPlayer src="/casts/chains-footer.cast" />

  `src` is relative to the site's root (docs/src/public/). The player is loaded
  in the browser only, since it needs the DOM. Recordings are made by
  docs/casts.jl (`just casts`); until one is, a note says so instead.
-->
<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { withBase } from 'vitepress'
import 'asciinema-player/dist/bundle/asciinema-player.css'

const props = withDefaults(
  defineProps<{
    src: string
    idleTimeLimit?: number
    speed?: number
    poster?: string
  }>(),
  { idleTimeLimit: 1, speed: 1, poster: 'npt:0:5' },
)

const container = ref<HTMLElement | null>(null)
const missing = ref(false)
let player: { dispose(): void } | undefined

onMounted(async () => {
  const url = withBase(props.src)
  const response = await fetch(url, { method: 'HEAD' }).catch(() => undefined)
  if (!response?.ok) {
    missing.value = true
    return
  }
  const AsciinemaPlayer = await import('asciinema-player')
  player = AsciinemaPlayer.create(url, container.value!, {
    idleTimeLimit: props.idleTimeLimit,
    speed: props.speed,
    poster: props.poster,
    fit: 'width',
  })
})

onBeforeUnmount(() => player?.dispose())
</script>

<template>
  <div class="asciinema-cast">
    <p v-if="missing" class="asciinema-cast-missing">
      This recording has not been made yet: run <code>just casts</code>.
    </p>
    <div v-else ref="container" />
  </div>
</template>

<style scoped>
.asciinema-cast {
  margin: 16px 0;
}
.asciinema-cast-missing {
  padding: 12px 16px;
  border-radius: 8px;
  background-color: var(--vp-c-bg-soft);
  color: var(--vp-c-text-2);
}
</style>

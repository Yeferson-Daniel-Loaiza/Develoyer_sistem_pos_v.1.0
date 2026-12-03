import { DOCUMENT } from '@angular/common';
import { Injectable, inject } from '@angular/core';

@Injectable({
  providedIn: 'root',
})
export class NotificationSoundService {
  private readonly document = inject(DOCUMENT);
  private audioContext: AudioContext | null = null;

  constructor() {
    this.document.addEventListener('pointerdown', this.unlockAudio, { once: true });
    this.document.addEventListener('keydown', this.unlockAudio, { once: true });
  }

  playNewOrder(): void {
    this.playSequence([660, 880]);
  }

  playOrderReady(): void {
    this.playReadySequence();
  }

  unlock(): void {
    this.unlockAudio();
  }

  private createAudioContext(): AudioContext | null {
    const view = this.document.defaultView as ({
      webkitAudioContext?: typeof AudioContext;
    }) | null;
    const AudioContextConstructor =
      typeof AudioContext !== 'undefined' ? AudioContext : view?.webkitAudioContext;
    if (!AudioContextConstructor) {
      console.warn('Este navegador no permite reproducir sonidos de notificación.');
      return null;
    }

    return new AudioContextConstructor();
  }

  private readonly unlockAudio = (): void => {
    try {
      this.audioContext ??= this.createAudioContext();
      if (!this.audioContext) return;

      void this.audioContext.resume().catch((error: unknown) => {
        console.warn('No se pudo activar el sonido de notificaciones:', error);
      });
    } catch (error: unknown) {
      console.warn('No se pudo activar el sonido de notificaciones:', error);
    }
  };

  private playReadySequence(): void {
    this.playSequence([880, 1046, 1318, 1046, 1318], 0.7, 0.3, 0.35);
  }

  private playSequence(
    frequencies: number[],
    volume = 0.5,
    noteDuration = 0.23,
    noteInterval = 0.27
  ): void {
    const audioContext = this.audioContext;
    if (!audioContext || audioContext.state !== 'running') return;

    const startTime = audioContext.currentTime;
    frequencies.forEach((frequency, index) => {
      const start = startTime + index * noteInterval;
      const oscillator = audioContext.createOscillator();
      const gain = audioContext.createGain();

      oscillator.type = 'triangle';
      oscillator.frequency.setValueAtTime(frequency, start);
      gain.gain.setValueAtTime(0.0001, start);
      gain.gain.exponentialRampToValueAtTime(volume, start + 0.02);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + noteDuration);
      oscillator.connect(gain);
      gain.connect(audioContext.destination);
      oscillator.start(start);
      oscillator.stop(start + noteDuration + 0.01);
    });
  }
}

import { COUNTDOWN_FROM_MS, MAX_RECORDING_MS } from "../voice/useVoiceRecorder";
import { formatClock } from "../voice/transcript";
import { Icon } from "../ui/Icon";
import type { VoiceInput } from "../voice/useVoiceInput";

/** Mic button and the states after it: recording (timer, Stop, Cancel),
 *  uploading, transcribing, failed (Retry, Record again). Presentational —
 *  all behaviour is in useVoiceInput. The transcript itself lands in the
 *  message box; sending stays the user's own tap. */
export function VoiceRecorderBar({ voice, disabled, compact }: { voice: VoiceInput; disabled?: boolean; compact?: boolean }) {
  const { phase, elapsedMs, error } = voice;
  const left = MAX_RECORDING_MS - elapsedMs;
  // Compact (phone composer): the mic lives in the message field, so the bar
  // only shows once there is something to stop, cancel, retry or read.
  if (compact && (phase === "idle" || phase === "starting") && !error) return null;
  return (
    <div className="voice-bar" aria-live="polite">
      {!compact && (phase === "idle" || phase === "starting") && (
        <button
          type="button"
          className="voice-button"
          aria-label="record voice message"
          disabled={disabled || phase === "starting"}
          onClick={voice.start}
        >
          <MicIcon /> {phase === "starting" ? "Starting…" : "Voice"}
        </button>
      )}
      {phase === "recording" && (
        <>
          <span className="voice-dot" aria-hidden="true" />
          <span className="voice-clock" role="timer" aria-label="recording time">
            {formatClock(elapsedMs)}
          </span>
          {elapsedMs >= COUNTDOWN_FROM_MS && (
            <span className="voice-countdown">{formatClock(left)} left</span>
          )}
          <button type="button" className="voice-button voice-stop" aria-label="stop recording" onClick={voice.stop}>
            Stop
          </button>
          <button type="button" className="voice-button" aria-label="cancel recording" onClick={voice.cancel}>
            Cancel
          </button>
        </>
      )}
      {(phase === "uploading" || phase === "transcribing") && (
        <>
          <span className="voice-working">{phase === "uploading" ? "Uploading…" : "Transcribing…"}</span>
          <button type="button" className="voice-button" aria-label="cancel transcription" onClick={voice.cancel}>
            Cancel
          </button>
        </>
      )}
      {phase === "failed" && (
        <>
          {voice.canRetry && (
            <button type="button" className="voice-button" aria-label="retry transcription" onClick={() => void voice.retry()}>
              Retry
            </button>
          )}
          <button type="button" className="voice-button" aria-label="record again" disabled={disabled} onClick={voice.start}>
            Record again
          </button>
        </>
      )}
      {error && <span className="voice-error" role="alert">{error}</span>}
    </div>
  );
}

export function MicIcon() {
  return <Icon name="mic" size="sm" />;
}

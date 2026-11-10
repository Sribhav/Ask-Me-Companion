# Package 1 — Resident-facing iOS app

## Outcome and boundary

Build the iPhone/iPad experience Maggie actually uses. The existing
[`resident-screen.html`](resident-screen.html) is the visual and copy reference,
not an iOS implementation. Build the app in SwiftUI. Package 2 owns confirmed
facts, answer decisions, access control, and human notifications; this package
renders those results and collects Maggie's requests.

The first usable release has four resident views: Home, Answer, Today so far,
and Waiting for help. The “behind the scenes” thought bubbles in the HTML are
presentation aids and must not appear in Maggie's app.

## Shared interface with Package 2

Agree on these objects before connecting the app to live services:

| Object | Required fields | Rule in the resident app |
| --- | --- | --- |
| `ResidentSnapshot` | resident ID, local date/time, display name, available prompts, confirmed timeline items | Show only resident-visible items returned by the service. |
| `AnswerDecision` | `confirmed` or `needs_human`, resident-facing text, optional source name/time, optional fact ID | Never turn a missing source into a confident answer. |
| `HelpRequestStatus` | request ID, `created`/`sent`/`acknowledged`/`closed`/`failed`, recipients, last update time | Show only the status the service can substantiate. |

The service contract may be REST, Supabase Edge Functions, or another thin API,
but the iOS code should access it through one replaceable client interface.
Develop against fictional fixtures until Package 2 passes its security gate.

## Step 1 — Create the native shell

1. Create an Xcode SwiftUI project and one resident-only navigation flow.
2. Add the warm, calm design tokens from the HTML: shared typography, spacing,
   rounded cards, and per-screen colors. Keep one obvious primary action on each
   screen.
3. Build Home with current time, a clear “Ask a question” action, familiar
   example prompts, and a visible “I need help” route.
4. Build Answer, Today so far, and Waiting for help from local fictional data.
5. Add accessibility labels for controls and meaningful images, support Dynamic
   Type, VoiceOver reading order, high contrast, and reduced motion. Test at
   enlarged text sizes rather than fixing text to one pixel size.

**Exit check:** On a real device, a tester can reach each view without a hidden
gesture or complex menu, and the layout remains usable with large text.

## Step 2 — Implement an honest question flow

1. Model `idle -> capturing -> resolving -> confirmed answer / needs human ->
   waiting` as explicit UI states. Prevent duplicate submissions while a request
   is in flight.
2. Start with a tap-to-ask button and a temporary typed-question field for
   development/testing. Example prompts should submit the same request as voice.
3. Show the service's answer verbatim, together with its source and confirmation
   time when supplied. “Read again” repeats the same answer; it does not query
   again or invent a new paraphrase.
4. For `needs_human`, offer a simple request-for-help action. Keep clinical or
   urgent matters out of the automated-answer path; the app must not present
   itself as an emergency service.
5. Handle no network, timeout, stale response, and cancellation with calm,
   truthful copy and a way to try again or request a person.

**Exit check:** A confirmed lunch question displays its sourced answer; a
missing or conflicting visit produces no guessed time and offers human help.

## Step 3 — Add speech without making it the only path

1. Request microphone and speech-recognition permission at the moment the
   feature is used. Explain what will happen in plain language.
2. Add short, user-initiated speech capture. Display actual states such as
   “Listening,” “Understanding,” and “Could not hear that.” Never show a
   listening indicator when the microphone is off.
3. Read answers aloud with `AVSpeechSynthesizer`. Provide replay, stop, and
   appropriate audio-session behavior when another app is playing sound.
4. Keep touch prompts and a typed/testing fallback if recognition is denied or
   unavailable. Test in a quiet room and with ordinary background noise.
5. Treat hands-free/ambient listening as a separate technical and privacy
   experiment. Do not make the initial app depend on it; conventional Apple
   speech-recognition tasks have a documented one-minute audio limit.

**Exit check:** Maggie can ask and hear the lunch answer by voice, and can
complete the same task when voice permissions are denied.

## Step 4 — Make Today so far trustworthy

1. Render a chronological list of confirmed, resident-visible moments from
   `ResidentSnapshot`; use local fictional fixtures until integration.
2. Keep the time and “Confirmed by …” provenance visible. Omit unconfirmed
   events rather than presenting them as memories.
3. Use bundled illustrations or authorized photos with useful alternative text.
   Do not infer that an event happened merely because an image exists.
4. Define empty-day, loading, and offline states. If cached data is shown,
   display when it was last updated.

**Exit check:** Today so far matches the service's confirmed timeline and
cannot display an unconfirmed meal, call, or visit as completed.

## Step 5 — Show a calm, truthful handoff

1. Let “Ask Erica” and “I need help” create a help request through Package 2.
   Save and reuse its request ID so a retry cannot create multiple requests.
2. Map backend states to simple copy: request created, message sent, person
   acknowledged, and unable to send. Do not claim Erica or Beth saw a push
   notification unless the service has an explicit acknowledgement.
3. Show Erica's name/avatar and Beth's involvement only if the backend says
   they are authorized recipients for this request.
4. Refresh status while the screen is open and after the app returns to the
   foreground. Keep a visible path back to Home.
5. Keep any jazz playback separate from the request's success state. If added
   later, provide play/pause, volume, and an option to leave it off.

**Exit check:** One tap creates one request; the screen updates from sent to
acknowledged without implying a person has arrived.

## Step 6 — Integrate, test, and pilot

1. Replace fixtures with the Package 2 client, retaining fixtures for previews
   and automated tests.
2. Test the full loop: caregiver confirms lunch at 12:00; Maggie asks; the app
   displays and speaks the sourced answer. Remove the fact and verify the
   human-handoff path.
3. Add UI tests for voice denial, no network, repeated taps, conflicting facts,
   stale cached data, notification failure, large text, and VoiceOver.
4. Test copy and interaction with caregivers and representative users. Record
   confusion points and adjust one screen at a time.
5. Release only fictional/test data until the privacy and access-control gates
   in Package 2 are complete.

**Package complete when:** the end-to-end demo works on an actual iPhone,
including the no-answer path, with no fabricated facts or notification claims.

## Later enhancements, after the core loop

- Live Beth location and ETA require Beth's explicit, revocable sharing
  permission, a reliable location source, and careful wording when data is old.
- Optional jazz and richer Today photos can improve comfort after basic
  usability is validated.
- Ambient listening needs a dedicated battery, permissions, privacy, and
  reliability study before it becomes a product promise.

## References

- [Apple accessibility guidance](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- [Apple speech-recognition limits and permissions](https://developer.apple.com/documentation/speech/sfspeechrecognizer)
- [Apple speech synthesis](https://developer.apple.com/documentation/AVFAudio/AVSpeechSynthesizer)
- [Package 2 — Caregiver, data, and handoff system](caregiver-data-handoff-package.md)

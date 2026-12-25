export type AnswerOutcome = "confirmed" | "needsHuman"

export type ResidentSnapshotResponse = {
  residentID: string
  displayName: string
  locationSummary: string
  localDate: string
  timezoneIdentifier: string
  dataAsOf: string
  prompts: string[]
  today: ResidentVisibleEventResponse[]
}

export type ResidentVisibleEventResponse = {
  id: string
  eventType: string
  startsAt: string
  endsAt: string
  summary: string
  detail: string | null
  location: string | null
  confirmationSource: string
  confirmedAt: string
  completed: boolean
}

export type ResidentAnswerResponse = {
  decisionID: string
  outcome: AnswerOutcome
  message: string
  detail: string | null
  location: string | null
  confirmationSource: string | null
  confirmedAt: string | null
  dataAsOf: string
  nextAction: "none" | "askPerson"
}

export type HelpRequestResponse = {
  requestID: string
  lifecycle: string
  createdAt: string
  sentAt: string | null
  acknowledgedAt: string | null
  staffResponse: string | null
  failureMessage: string | null
}

export type VoiceSafeError = {
  error: string
  message: string
}

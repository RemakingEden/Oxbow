export class PublicationCooldownExceeded extends Error {
  constructor(public readonly retryAfterSeconds: number) {
    super("Wait before adding another photograph at this spot");
  }
}

# Photo moderation implementation and verification

Follow the [agreed design](../specs/2026-12-17-photo-moderation-design.md).
Keep the feature branch separate from development through device testing.

1. Exercise invalid report requests, duplicate submissions, authenticated
   actions and timestamp-only inventory changes in backend tests. Separate
   persistence from handlers and document routes and headers in OpenAPI.
2. Test malformed contributor fields and legacy photos. Pass the local
   community store to the app and upload clients explicitly. Verify that
   agreement survives a restart and applies across projects.
3. Test the displayed photo during loading and blending. Bind actions to
   the visible published frame and prevent targeting a pending selection.
4. Verify project identity before sending admin credentials. Decode reports
   into typed objects and refresh shared state after moderation actions.
5. Run the backend and Flutter suites, static checks and independent review.
   Back up the test project, deploy the API and check its identity and health.
   Test with two installations. Submit a report, verify the queue, compare
   local hiding with an administrator block and retry an upload.

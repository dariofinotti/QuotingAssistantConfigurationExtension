# Instructions for coding agents

Deploy and verify this extension in a Revenue Cloud (RLM / QuantumBit) org. Read `README.md` first; this file is the short checklist.

## Rules
- Use the `sf` CLI with `--target-org <alias>`. Never pass an access token on the command line.
- Never edit files in `force-app/` to hard-code org values. Placeholders (`__INSTANCE_URL__`, `__CONTACT_EMAIL__`, `__RUN_AS_USERNAME__`) are filled in only in a temporary staging copy by `scripts/deploy.sh`.
- Never activate the agent or enter the OAuth client secret without the user: activation changes live behavior, and the secret is only shown in the Setup UI.
- Do not remove `RLM_AI_ConfigRuleMessages` calls or the `reprice()` step in `RLM_AI_BundleConfiguratorService`: they carry rule messages and prices (see README, "Design notes").
- Keep `.agent` edits minimal. Publishing creates a new Inactive BotVersion each time.

## Checklist
1. `sf org display -o <alias>`: confirm the org and note the username that should run the credential flow (the run-as user).
2. `scripts/deploy.sh -o <alias> -u <run-as-username> --dry-run`: validate. Fix anything it reports; the prerequisite check fails if the base RLM agent services are missing.
3. `scripts/deploy.sh -o <alias> -u <run-as-username> [-e <contact-email>]`: deploy, test, assign the permission set, publish an inactive agent version.
4. Ask the user to complete the manual step in the README (paste the Consumer Key/Secret into the External Credential principal).
5. `sf apex run -o <alias> -f scripts/check_named_credential.apex`: expect `NC_CHECK HTTP 200`.
6. Ask the user before `sf agent activate -o <alias> -n RLM_Quoting_Assistant`.

## Common failures
| Symptom | Cause / fix |
|---|---|
| `invalid_grant: no client credentials user enabled` | The External Client App policy did not save. Re-run the deploy; confirm `isClientCredentialsFlowEnabled` and the run-as user in Setup > External Client App Manager > RLM Configurator API > Policies. |
| `invalid_app_access: user is not admin approved` | `permittedUsersPolicyType` must stay `AllSelfAuthorized`. |
| HTTP 401/403 from `callout:RLM_ConfiguratorApi` | Client ID/secret not entered, or the permission set is not assigned to the user running the agent. |
| `Unauthorized endpoint` | The Named Credential was not deployed or its URL does not match the org's My Domain. |
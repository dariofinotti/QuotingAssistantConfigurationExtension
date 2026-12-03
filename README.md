# Quoting Assistant Configuration Extension

Extends the Revenue Cloud **Quoting Assistant** Agentforce agent (`RLM_Quoting_Assistant`) so it can **configure product bundles on a quote** from chat, run configuration rules and pricing, and **show the rule messages** (info, warning, error, suggestions) back to the user.

Built and verified on Salesforce release 264 (API v67.0) in a QuantumBit demo org. It is designed to be reused in another QB org and deployed by a person or a coding agent (see [AGENTS.md](AGENTS.md)).

## What it can do

| Capability | How |
|---|---|
| Add components to a bundle on a quote | `Configure_Bundle_Components` action calls the Headless Configurator Connect APIs (`load-instance`, `get-instance`, `add-nodes`, `save-instance`). |
| Remove components from a bundle | Same action (`delete-nodes`), by product name. Add and remove can be done in one request and one save. |
| Name-based requests | The user gives product names. The Apex reads the bundle from the configurator and validates names against the catalog; the agent never handles line Ids. |
| Rules and pricing run on every change | Configuration rules run in the configurator session; the saved quote is then repriced so the new lines get net price, totals and terms. |
| Show configuration messages in chat | Info, warning and error rule messages, bundle validation (for example "select a minimum of 1 child product") and product suggestions are shown once, each on its own line. |
| Rule messages after attribute changes | The existing `Configure_Product_Attributes` action now also returns rule messages and suggestions. |
| Error-level rules block the save | If the rules reject a change, nothing is saved and the agent says why. |

### Prompt examples

Bundle components:
- "Add Software Maintenance to the QuantumBit Complete Solution bundle on this quote."
- "Add the Nitrogen Assist Gas Subscription component to the PrecisionBeam+ Laser Cutting System."
- "Remove Database and add Software Maintenance in the Complete Solution bundle."
- "Configure adding Nitrogen Assist Gas Subscription."

Attributes (existing flow, now with messages):
- "Change the laser power attribute to Ultra (15 kW) on the PrecisionBeam+ Laser Cutting System."

Switching quotes first (preview or no record page):
- "Switch to Quote 1 for New Opportunity for Greenfelder-Wolf, then add Maintenance Plan to the Laser Cutting System."

What to expect in the reply: a one-line summary (what was added or removed), then each rule message once, for example
`Warning: ... Select a minimum of 1 child products ...` and `Suggestion: Consider adding the Remote Monitoring Platform ...`.

### Limits
- Works on bundles that already exist on the quote; it does not create a bundle line.
- Component-group warnings (min/max) are shown after bundle edits, not after attribute changes. After an attribute change the rules lookup returns info messages and suggestions only.
- Removing a component and adding it back creates a new line (the configurator is stateless).
- Needs the Product Configurator API (`HeadlessConfiguratorUser` permission) and the Revenue Cloud Configurator feature enabled.

## What is in this repo

```
force-app/main/default/
  classes/                      Apex: RLM_AI_BundleConfiguratorService (+Selector, +Test),
                                RLM_AI_ConfiguratorApiClient, RLM_AI_ConfigRuleMessages (+Test),
                                RLM_AI_ProductAttributeSaveService (updated: returns rule messages)
  flows/                        RLM_AI_Configure_Product_Attributes (updated: new output),
                                RLM_AI_Find_Products (required by the agent script)
  permissionsets/               RLM_HeadlessConfiguratorApi
  externalCredentials/          RLM_ConfiguratorApi_EC   (OAuth 2.0 client credentials)
  namedCredentials/             RLM_ConfiguratorApi
  externalClientApps/           RLM_Configurator_API
  extlClntAppOauthSettings/     OAuth settings (scope: Api)
  extlClntAppOauthPolicies/     Client credentials flow + run-as user
agent/aiAuthoringBundles/RLM_Quoting_Assistant/   Agent Script (published with `sf agent publish`)
scripts/deploy.sh               One-command deploy (placeholders filled in a temp copy)
scripts/check_named_credential.apex   Credential smoke test
```

Org-specific values are placeholders in the repo: `__INSTANCE_URL__`, `__CONTACT_EMAIL__`, `__RUN_AS_USERNAME__`. `deploy.sh` fills them in a temporary staging copy, so the repo stays reusable.

## Prerequisites

1. A Revenue Cloud / QuantumBit org with the Quoting Assistant base already deployed: the `RLM_AI_*` Apex services and flows, and the agent `RLM_Quoting_Assistant` (from the [rlm-base-dev](https://github.com/bgaldino/rlm-base-dev) `unpackaged/post_agents` bundle). This extension updates `RLM_AI_ProductAttributeSaveService`, `RLM_AI_Configure_Product_Attributes` and `RLM_AI_Find_Products` and the agent script, so deploy it on top. `deploy.sh` checks the base is present.
2. Salesforce CLI (`sf`) logged in to the org: `sf org login web -a <alias>`.
3. `python3` and `bash` (used by the script).
4. A **run-as user** for the OAuth client-credentials flow (the demo uses an admin; a dedicated integration user is better). It must have the Product Configurator API permission, which the permission set below provides.
5. System Administrator (or equivalent) to deploy External Client Apps and credentials.

## Deploy

```bash
git clone https://github.com/dariofinotti/QuotingAssistantConfigurationExtension
cd QuotingAssistantConfigurationExtension

# 1. Validate only
scripts/deploy.sh -o <org-alias> -u <run-as-username> -e <contact-email> --dry-run

# 2. Deploy, test, assign the permission set, publish an inactive agent version
scripts/deploy.sh -o <org-alias> -u <run-as-username> -e <contact-email>
```

Use `--skip-agent` to deploy only the metadata. The script never activates the agent.

### Manual step: OAuth client ID and secret
The secret is only shown in the Setup UI, so this step cannot be scripted.

1. Setup > **External Client App Manager** > **RLM Configurator API** > Settings > OAuth Settings: copy the **Consumer Key** and **Consumer Secret**.
2. Setup > **Named Credentials** > **External Credentials** > **RLM Configurator API EC** > Principals > **RLM_ConfiguratorApi** > Edit: paste them as Client ID and Client Secret, and save.
   Leave the PKCE option as it is: it does not apply to client credentials.
3. Verify:
   ```bash
   sf apex run -o <org-alias> -f scripts/check_named_credential.apex
   ```
   The output should contain `NC_CHECK HTTP 200`.

### Activate
```bash
sf agent activate -o <org-alias> -n RLM_Quoting_Assistant
```
Activating a new version deactivates the previous one. Test the Inactive version first in Agentforce Builder (choose the new version, open a quote, run a prompt above).

## Design notes (read before changing the Apex)

- **Named Credential, not a session token.** In an Agentforce runtime `UserInfo.getSessionId()` is null, so the Apex calls the Configurator APIs through `callout:RLM_ConfiguratorApi` (OAuth client credentials, run-as user). Keep the External Client App policy `permittedUsersPolicyType` at `AllSelfAuthorized`: `AdminApprovedPreAuthorized` fails with `invalid_app_access` because the app can't be granted through a permission set.
- **Why a reprice after the save.** `save-instance` writes the new lines but not the prices computed in the configurator session (the saved line has a list price but empty net price and totals). The service forces a reprice through Place Sales Transaction right after saving.
- **Order matters.** The configurator reload (a callout) must happen before the reprice (it performs DML): Apex does not allow callouts after uncommitted DML.
- **Where messages come from.** `add-nodes`/`delete-nodes` responses return only the messages their own change raised, so they are used only to block the save on errors. The messages shown to the user come from a reload of the saved quote (includes bundle validation) plus the `runConfigRules` invocable action (adds product suggestions). `runConfigRules` works with just the quote Id and makes no HTTP callout, so it is safe after DML. The attribute path can only use `runConfigRules` for this reason.
- **Quote line Ids are never typed by the model.** The attribute actions (`Get_Product_Attribute_Options`, `Get_Quote_Line_Attributes`, `Configure_Product_Attributes`, `Confirm_Product_Configuration_Summary`) take `quoteLineItemId` from the `lastQuoteLineItemId` variable, which is set by `Get_QuoteLineItem_from_Quote` (or from the record page on a quote line). Letting the model copy the Id caused it to pass a corrupted Id and fail with "system-level issue reading the attribute configuration".
- **Agent wiring.** The action output `message` is hidden (`is_displayable: False`) so Builder doesn't print it a second time; the agent instructions tell the model to relay each message once.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `invalid_grant: no client credentials user enabled` | Re-run the deploy; check Setup > External Client App Manager > RLM Configurator API > Policies: Client Credentials Flow enabled with the run-as user. |
| `invalid_app_access: user is not admin approved` | Set the policy's permitted users to "All users may self-authorize". |
| `NC_CHECK HTTP 401/403` | Client ID/secret missing or wrong, or the permission set is not assigned to the user that runs the agent and the run-as user. |
| `Unauthorized endpoint` / callout fails | Named Credential not deployed, or its URL differs from the org's My Domain URL. |
| Components added but prices empty | The reprice step failed; the agent reply says so. Check that the quote has a price book and active price book entries for the component. |
| Agent does not call the bundle action | Confirm the new agent version is the active one and the request names a component of a bundle already on the quote. |

## Verification status
Apex tests (`RLM_AI_BundleConfiguratorServiceTest`, `RLM_AI_ConfigRuleMessagesTest`, `RLM_AI_ProductAttributeSaveServiceTest`) pass in the source org, and the flow was verified end to end through the agent (add components, messages, pricing). The External Client App metadata was retrieved from that org; if a fresh org rejects it, create the app by hand in the UI (OAuth scope `Api`, Client Credentials Flow on, run-as user set, "All users may self-authorize") using the same name, `RLM Configurator API`.

## License
No license specified. Add one before sharing outside your team.

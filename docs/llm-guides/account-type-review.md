# Account type review

Enable Preview Features to review an Other Asset from its account page or from the reminder in Zakat. Users with owner or full-control account permissions can choose Vehicle, Property or Keep Other Asset. Later closes the review. Existing Zakat details are reviewed independently.

## Optional Gemini suggestions

1. Create an authorization key in Google AI Studio.
2. Add these values to the Rails server environment or ignored local configuration. Start the web process with that environment.

```dotenv
GEMINI_API_KEY=<your-private-key>
GEMINI_MODEL=gemini-3.1-flash-lite
GEMINI_REQUEST_TIMEOUT=8
```

The timeout accepts 2–20 seconds. The preview feature also checks the user's AI consent before sending a request. This route uses Gemini's OpenAI-compatible Chat Completions endpoint and leaves the configured chat and other AI routes in place. Manual review is available without these variables.

A user-requested suggestion sends a bounded account name, existing notes or an explicit clarification, the locale and eligible target keys. The controller filters submitted descriptions from parameter logs. A suggestion is reused until the account name or notes change. A stored request claim prevents simultaneous repeated prompts, and the confirmation form works without calling the model.

Google provides the [API-key setup](https://ai.google.dev/gemini-api/docs/api-key), [supported model details](https://ai.google.dev/gemini-api/docs/models/gemini-3.1-flash-lite), [structured output format](https://ai.google.dev/gemini-api/docs/structured-output) and [compatible endpoint](https://ai.google.dev/gemini-api/docs/openai).

## Conversion and historical assessments

Conversion supports manual Other Asset accounts without holdings or trades. Vehicle and Property use the same non-cash materialization as Other Asset. Confirmation locks and rechecks the account, saves the target model, switches the delegated association, removes the old OtherAsset row and saves the review audit atomically. Existing entries, balances and sharing stay on the account.

The conversion is immediate for the account UI. Zakat resolves the original type through the confirmation day and the new type from the following day, using date-only assessments. A new category needs its own dated factual review. Saved assessments and payments keep their stored details.

Gold would require a compatible migration into an investment history. Gold and silver can be reviewed directly from the type review dialog using the existing Zakat metal form. Gemini can suggest that review. The user confirms the weight and purity and saves the dated facts. Inventory and personal belongings can remain Other Asset. Linked accounts, histories containing trades or holdings, and other native targets are outside this conversion path.

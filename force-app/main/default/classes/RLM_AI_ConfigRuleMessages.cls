/**
 * Collects the configuration-rule messages (info, warning, error) and product suggestions that
 * currently apply to a quote, using the standard runConfigRules invocable action.
 *
 * Messages are evaluated against the saved quote, so they reflect the final state after an
 * attribute change or a bundle edit. The action needs only the quote Id (verified in 264) and
 * makes no HTTP callout, so it is safe to call after DML in the same transaction.
 */
public with sharing class RLM_AI_ConfigRuleMessages {
    @TestVisible
    private static final String ACTION_NAME = 'runConfigRules';

    /** Prefix before the " | "-separated message list in action outputs; the agent keys on it. */
    public static final String MESSAGES_LABEL = 'Configuration messages:';

    /** Returns display-ready lines such as "Info: ..." or "Warning: ..."; never throws. */
    public static List<String> forQuote(Id quoteId) {
        try {
            Invocable.Action action = Invocable.Action.createStandardAction(ACTION_NAME);
            action.setInvocationParameter('transactionId', String.valueOf(quoteId));
            List<Invocable.Action.Result> results = action.invoke();
            if (results == null || results.isEmpty() || !results[0].isSuccess()) {
                return new List<String>();
            }
            return format(results[0].getOutputParameters());
        } catch (Exception e) {
            // Messages are informational: a rules lookup failure must not undo a saved change.
            System.debug(LoggingLevel.WARN, 'Config rule messages unavailable: ' + e.getMessage());
            return new List<String>();
        }
    }

    /** Parses the action output (the ConfigRuleResult under configRuleResult). */
    @TestVisible
    private static List<String> format(Map<String, Object> output) {
        List<String> lines = new List<String>();
        if (output == null || output.get('configRuleResult') == null) {
            return lines;
        }
        Object parsed = JSON.deserializeUntyped(JSON.serialize(output.get('configRuleResult')));
        if (!(parsed instanceof Map<String, Object>)) {
            return lines;
        }
        Map<String, Object> result = (Map<String, Object>) parsed;
        for (Map<String, Object> rule : asMaps(result.get('messageRules'))) {
            String label = severityLabel(String.valueOf(rule.get('severity')));
            for (Object text : asList(rule.get('messages'))) {
                if (text != null && String.isNotBlank(String.valueOf(text))) {
                    lines.add(label + ': ' + String.valueOf(text));
                }
            }
        }
        for (Map<String, Object> rec : asMaps(result.get('productRecommendationRules'))) {
            if (rec.get('message') != null && String.isNotBlank(String.valueOf(rec.get('message')))) {
                lines.add('Suggestion: ' + String.valueOf(rec.get('message')));
            }
        }
        for (Object err : asList(result.get('errors'))) {
            if (err != null) {
                lines.add('Error: ' + String.valueOf(err));
            }
        }
        return lines;
    }

    private static String severityLabel(String severity) {
        String normalized = severity == null ? '' : severity.toUpperCase();
        if (normalized == 'ERROR') {
            return 'Error';
        }
        return normalized == 'WARNING' || normalized == 'WARN' ? 'Warning' : 'Info';
    }

    private static List<Object> asList(Object value) {
        return value instanceof List<Object> ? (List<Object>) value : new List<Object>();
    }

    private static List<Map<String, Object>> asMaps(Object value) {
        List<Map<String, Object>> maps = new List<Map<String, Object>>();
        for (Object item : asList(value)) {
            if (item instanceof Map<String, Object>) {
                maps.add((Map<String, Object>) item);
            }
        }
        return maps;
    }
}

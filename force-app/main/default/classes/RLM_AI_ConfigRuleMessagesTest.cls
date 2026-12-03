@isTest
private class RLM_AI_ConfigRuleMessagesTest {
    @isTest
    static void formatsMessagesSuggestionsAndErrors() {
        Map<String, Object> result = new Map<String, Object>{
            'messageRules' => new List<Object>{
                new Map<String, Object>{ 'severity' => 'INFO', 'messages' => new List<Object>{ 'Nitrogen is recommended.' } },
                new Map<String, Object>{ 'severity' => 'WARNING', 'messages' => new List<Object>{ 'Choose 1 child.' } },
                new Map<String, Object>{ 'severity' => 'ERROR', 'messages' => new List<Object>{ 'Not allowed.' } }
            },
            'productRecommendationRules' => new List<Object>{
                new Map<String, Object>{ 'message' => 'Consider Remote Monitoring.' }
            },
            'errors' => new List<Object>{ 'Rule engine failed.' }
        };
        List<String> lines = RLM_AI_ConfigRuleMessages.format(new Map<String, Object>{ 'configRuleResult' => result });
        System.assertEquals(
            new List<String>{
                'Info: Nitrogen is recommended.', 'Warning: Choose 1 child.', 'Error: Not allowed.',
                'Suggestion: Consider Remote Monitoring.', 'Error: Rule engine failed.'
            },
            lines);
    }

    @isTest
    static void toleratesEmptyOrUnexpectedOutput() {
        System.assert(RLM_AI_ConfigRuleMessages.format(null).isEmpty());
        System.assert(RLM_AI_ConfigRuleMessages.format(new Map<String, Object>()).isEmpty());
        System.assert(RLM_AI_ConfigRuleMessages.format(new Map<String, Object>{ 'configRuleResult' => 'odd' }).isEmpty());
        System.assert(RLM_AI_ConfigRuleMessages.format(new Map<String, Object>{
            'configRuleResult' => new Map<String, Object>{ 'messageRules' => new List<Object>{ 'bad', new Map<String, Object>{ 'severity' => null } } }
        }).isEmpty());
    }

    @isTest
    static void forQuoteNeverThrows() {
        System.assertNotEquals(null, RLM_AI_ConfigRuleMessages.forQuote(null));
    }
}

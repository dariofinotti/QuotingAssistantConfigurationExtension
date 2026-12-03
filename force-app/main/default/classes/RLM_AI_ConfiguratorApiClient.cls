/**
 * Thin HTTP client for the Revenue Cloud Headless Configurator Connect REST
 * APIs (/connect/cpq/configurator/actions/{action}).
 *
 * The client calls back into the same org through the RLM_ConfiguratorApi Named
 * Credential (OAuth client credentials, run as a dedicated integration user).
 * That user needs the "Product Configurator API User" user permission
 * (HeadlessConfiguratorUser), otherwise the platform answers
 * FUNCTIONALITY_NOT_ENABLED [IHeadlessConfiguratorFamily].
 *
 * The configurator reports failures in two ways and both are surfaced as a
 * ConfiguratorApiException with a readable message:
 *  - a non-2xx HTTP status (body is a JSON array of {errorCode, message}), or
 *  - HTTP 200 with success=false and errors[] ({code, message}) in the body.
 *
 * @example
 * Map<String, Object> loaded = RLM_AI_ConfiguratorApiClient.post(
 *     'load-instance', new Map<String, Object>{ 'transactionId' => quoteId });
 */
public with sharing class RLM_AI_ConfiguratorApiClient {

    @TestVisible
    private static final String API_VERSION = 'v67.0';
    private static final String NAMED_CREDENTIAL = 'callout:RLM_ConfiguratorApi';
    private static final String ACTIONS_PATH = '/services/data/' + API_VERSION + '/connect/cpq/configurator/actions/';
    private static final Integer TIMEOUT_MS = 120000;
    private static final Integer HTTP_OK_MIN = 200;
    private static final Integer HTTP_OK_MAX = 299;
    private static final String MESSAGE_TYPE_ERROR = 'error';

    /** Raised for any transport, HTTP, parsing, or configurator-reported failure. */
    public class ConfiguratorApiException extends Exception {}

    /**
     * Posts a JSON body to a configurator action and returns the parsed response.
     *
     * @param action Action name, for example load-instance, add-nodes, delete-nodes, save-instance
     * @param body Request body; serialized as JSON
     * @return Parsed JSON response body as a map
     * @throws ConfiguratorApiException when the call or the configurator reports a failure
     */
    public static Map<String, Object> post(String action, Map<String, Object> body) {
        HttpRequest req = new HttpRequest();
        // The Named Credential authenticates as its run-as user (OAuth client credentials). An agent
        // action has no UI session, so UserInfo.getSessionId() is null there and cannot be used.
        req.setEndpoint(NAMED_CREDENTIAL + ACTIONS_PATH + action);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setTimeout(TIMEOUT_MS);
        req.setBody(JSON.serialize(body));

        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (CalloutException e) {
            throw new ConfiguratorApiException('The ' + action + ' call could not be completed: ' + e.getMessage(), e);
        }

        Object parsed = parseBody(action, res.getBody());
        Integer status = res.getStatusCode();
        if (status < HTTP_OK_MIN || status > HTTP_OK_MAX) {
            throw new ConfiguratorApiException(
                'The ' + action + ' call failed (HTTP ' + status + '): ' + describeErrors(parsed));
        }
        Map<String, Object> result = parsed instanceof Map<String, Object>
            ? (Map<String, Object>) parsed
            : new Map<String, Object>();
        if (result.get('success') == false) {
            throw new ConfiguratorApiException('The ' + action + ' call failed: ' + describeErrors(result));
        }
        return result;
    }

    /**
     * Collects the configurator rule/validation messages from a response.
     *
     * @param response Parsed response from post()
     * @param errorsOnly When true, returns only messages whose messageType is error
     * @return Message texts, empty when there are none
     */
    public static List<String> extractMessages(Map<String, Object> response, Boolean errorsOnly) {
        List<String> messages = new List<String>();
        for (Map<String, Object> message : readMessages(response)) {
            if (!errorsOnly || MESSAGE_TYPE_ERROR.equalsIgnoreCase(String.valueOf(message.get('messageType')))) {
                messages.add(decodeHtml(String.valueOf(message.get('message'))));
            }
        }
        return messages;
    }

    /**
     * Same messages labeled by type for display, such as "Warning: Select a minimum of 1 ...".
     * Labels match RLM_AI_ConfigRuleMessages so the two sources can be de-duplicated.
     */
    public static List<String> describeMessages(Map<String, Object> response) {
        List<String> lines = new List<String>();
        for (Map<String, Object> message : readMessages(response)) {
            String type = String.valueOf(message.get('messageType')).toLowerCase();
            String label = type == MESSAGE_TYPE_ERROR ? 'Error' : (type == 'warning' ? 'Warning' : 'Info');
            lines.add(label + ': ' + decodeHtml(String.valueOf(message.get('message'))));
        }
        return lines;
    }

    private static List<Map<String, Object>> readMessages(Map<String, Object> response) {
        List<Map<String, Object>> messages = new List<Map<String, Object>>();
        if (response == null || !(response.get('configuratorMessages') instanceof Map<String, Object>)) {
            return messages;
        }
        for (Object entries : ((Map<String, Object>) response.get('configuratorMessages')).values()) {
            if (!(entries instanceof List<Object>)) {
                continue;
            }
            for (Object entry : (List<Object>) entries) {
                if (entry instanceof Map<String, Object> && ((Map<String, Object>) entry).get('message') != null) {
                    messages.add((Map<String, Object>) entry);
                }
            }
        }
        return messages;
    }

    /** The API HTML-escapes rule messages (for example an apostrophe arrives as &amp;#39;). */
    private static String decodeHtml(String text) {
        return text.replace('&#39;', '\'').replace('&quot;', '"').replace('&lt;', '<')
            .replace('&gt;', '>').replace('&amp;', '&');
    }

    private static Object parseBody(String action, String responseBody) {
        if (String.isBlank(responseBody)) {
            return null;
        }
        try {
            return JSON.deserializeUntyped(responseBody);
        } catch (JSONException e) {
            throw new ConfiguratorApiException('The ' + action + ' call returned an unreadable response.', e);
        }
    }

    /**
     * Handles both error shapes: [{errorCode,message}] and {errors:[{code,message}]}.
     *
     * @param parsed Parsed response body
     * @return Readable error text
     */
    private static String describeErrors(Object parsed) {
        List<String> texts = new List<String>();
        List<Object> entries = new List<Object>();
        if (parsed instanceof List<Object>) {
            entries = (List<Object>) parsed;
        } else if (parsed instanceof Map<String, Object>) {
            Map<String, Object> asMap = (Map<String, Object>) parsed;
            if (asMap.get('errors') instanceof List<Object>) {
                entries = (List<Object>) asMap.get('errors');
            } else if (asMap.get('message') != null) {
                texts.add(String.valueOf(asMap.get('message')));
            }
        }
        for (Object entry : entries) {
            if (entry instanceof Map<String, Object>) {
                Map<String, Object> error = (Map<String, Object>) entry;
                if (error.get('message') != null) {
                    texts.add(String.valueOf(error.get('message')));
                }
            }
        }
        return texts.isEmpty() ? 'no error detail was returned.' : String.join(texts, ' ');
    }
}

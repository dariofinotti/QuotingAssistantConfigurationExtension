@isTest
private class RLM_AI_BundleConfiguratorServiceTest {

    // Well-formed ids with real key prefixes; records are in-memory only.
    private static final Id QUOTE_ID = '0Q0xx0000000001AAA';
    private static final Id BUNDLE_LINE_ID = '0QLxx0000000001AAA';
    private static final Id CHILD_LINE_ID = '0QLxx0000000002AAA';
    private static final Id BUNDLE_PRODUCT_ID = '01txx0000000001AAA';
    private static final Id CHILD_PRODUCT_ID = '01txx0000000002AAA';
    private static final Id NEW_PRODUCT_ID = '01txx0000000003AAA';
    private static final Id OTHER_PRODUCT_ID = '01txx0000000004AAA';
    private static final Id PRC_ID = '0dSxx0000000001AAA';
    private static final Id OTHER_PRC_ID = '0dSxx0000000002AAA';
    private static final Id PSM_ID = '0jPxx0000000001AAA';
    private static final Id PSM_ID_2 = '0jPxx0000000002AAA';
    private static final Id PBE_ID = '01uxx0000000001AAA';
    private static final Id PRICEBOOK_ID = '01sxx0000000001AAA';
    private static final String CONTEXT_ID = 'ctx-123';

    /** Routes by endpoint suffix, records every request, and can fail one action. */
    private class ConfiguratorMock implements HttpCalloutMock {
        public List<String> actions = new List<String>();
        public List<String> endpoints = new List<String>();
        public Map<String, Map<String, Object>> bodiesByAction = new Map<String, Map<String, Object>>();
        public String failAction;
        public Integer failStatus = 400;
        public String failBody = '[{"errorCode":"INVALID_INPUT","message":"Bad node path"}]';
        public String loadBody = '{"contextId":"' + CONTEXT_ID + '","success":true,"errors":[]}';
        public String instanceBody;
        public String deleteBody;
        public String mutationBody = '{"success":true,"errors":[],"configuratorMessages":{}}';
        public Boolean throwOnSend = false;

        /** The bundle has one component line: the "Database" product, or Software Maintenance when selected. */
        public ConfiguratorMock(Boolean maintenanceAlreadySelected) {
            String childProduct = maintenanceAlreadySelected ? String.valueOf(NEW_PRODUCT_ID) : String.valueOf(CHILD_PRODUCT_ID);
            String childName = maintenanceAlreadySelected ? 'Software Maintenance' : 'Database';
            instanceBody = '{"errors":[],"transaction":{"SalesTransaction":[{"id":"' + QUOTE_ID + '","SalesTransactionItem":['
                + '{"id":"' + BUNDLE_LINE_ID + '","Product":"' + BUNDLE_PRODUCT_ID + '","ProductName":"Complete Solution"},'
                + '{"id":"' + CHILD_LINE_ID + '","Product":"' + childProduct + '","ProductName":"' + childName + '",'
                + '"SalesTrxnItemRelationship":[{"MainItem":"' + BUNDLE_LINE_ID + '","AssociatedItem":"' + CHILD_LINE_ID + '"}]}'
                + ']}]}}';
        }

        public HttpResponse respond(HttpRequest req) {
            if (throwOnSend) {
                throw new CalloutException('Read timed out');
            }
            String action = req.getEndpoint().substringAfterLast('/');
            actions.add(action);
            endpoints.add(req.getEndpoint());
            bodiesByAction.put(action, (Map<String, Object>) JSON.deserializeUntyped(req.getBody()));
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (action == failAction) {
                res.setStatusCode(failStatus);
                res.setBody(failBody);
            } else {
                res.setStatusCode(200);
                res.setBody(action == 'load-instance' ? loadBody
                    : (action == 'get-instance' ? instanceBody
                    : (action == 'save-instance' ? '{"success":true,"errors":[]}'
                    : (action == 'delete-nodes' && deleteBody != null ? deleteBody : mutationBody))));
            }
            return res;
        }
    }

    /** In-memory catalog data so the orchestration is tested without Revenue Cloud fixtures. */
    private class FakeSelector extends RLM_AI_BundleConfiguratorSelector {
        public Boolean quoteFound = true;
        public Boolean hasPricebook = true;
        public Boolean componentAllowed = true;
        public List<ProductSellingModelOption> options;
        public List<PricebookEntry> entries;

        public FakeSelector() {
            options = new List<ProductSellingModelOption>{
                (ProductSellingModelOption) JSON.deserialize(
                    '{"Product2Id":"' + NEW_PRODUCT_ID + '","ProductSellingModelId":"' + PSM_ID + '","IsDefault":true}',
                    ProductSellingModelOption.class)
            };
            entries = new List<PricebookEntry>{
                (PricebookEntry) JSON.deserialize(
                    '{"Id":"' + PBE_ID + '","UnitPrice":50,"Product2Id":"' + NEW_PRODUCT_ID
                    + '","ProductSellingModelId":"' + PSM_ID + '"}',
                    PricebookEntry.class)
            };
        }

        public override Quote getQuote(Id quoteId) {
            if (!quoteFound) {
                return null;
            }
            String currencyJson = UserInfo.isMultiCurrencyOrganization() ? ',"CurrencyIsoCode":"USD"' : '';
            String pricebookJson = hasPricebook ? '"Pricebook2Id":"' + PRICEBOOK_ID + '"' : '"Name":"Q"';
            return (Quote) JSON.deserialize('{"Id":"' + QUOTE_ID + '",' + pricebookJson + currencyJson + '}', Quote.class);
        }

        public override List<ProductRelatedComponent> getComponents(Id parentProductId, Set<Id> childProductIds) {
            List<ProductRelatedComponent> found = new List<ProductRelatedComponent>();
            if (componentAllowed && childProductIds.contains(NEW_PRODUCT_ID)) {
                found.add((ProductRelatedComponent) JSON.deserialize(
                    '{"Id":"' + PRC_ID + '","ChildProductId":"' + NEW_PRODUCT_ID
                    + '","Quantity":2,"DoesBundlePriceIncludeChild":true,"QuantityScaleMethod":"Constant",'
                    + '"ChildProduct":{"attributes":{"type":"Product2"},"Name":"Software Maintenance"}}',
                    ProductRelatedComponent.class));
            }
            return found;
        }

        public override List<ProductRelatedComponent> getBundleComponents(Id parentProductId) {
            List<ProductRelatedComponent> all = new List<ProductRelatedComponent>();
            if (componentAllowed) {
                all.addAll(getComponents(parentProductId, new Set<Id>{ NEW_PRODUCT_ID }));
            }
            all.add((ProductRelatedComponent) JSON.deserialize(
                '{"Id":"' + OTHER_PRC_ID + '","ChildProductId":"' + OTHER_PRODUCT_ID
                + '","ChildProduct":{"attributes":{"type":"Product2"},"Name":"Software Training"}}',
                ProductRelatedComponent.class));
            return all;
        }

        public override List<ProductSellingModelOption> getSellingModelOptions(Set<Id> productIds) {
            return options;
        }

        public override List<PricebookEntry> getPricebookEntries(Id pricebookId, String currencyCode, Set<Id> productIds) {
            return entries;
        }
    }

    private static RLM_AI_BundleConfiguratorService.ConfigRequest request(List<String> toAdd, List<String> toRemove) {
        RLM_AI_BundleConfiguratorService.ConfigRequest req = new RLM_AI_BundleConfiguratorService.ConfigRequest();
        req.quoteId = QUOTE_ID;
        req.componentProductNamesToAdd = toAdd;
        req.componentProductNamesToRemove = toRemove;
        return req;
    }

    private static RLM_AI_BundleConfiguratorService.ConfigResult run(
        RLM_AI_BundleConfiguratorService.ConfigRequest req, ConfiguratorMock mock, FakeSelector fake
    ) {
        RLM_AI_BundleConfiguratorService.selector = fake;
        Test.setMock(HttpCalloutMock.class, mock);
        List<RLM_AI_BundleConfiguratorService.ConfigResult> results =
            RLM_AI_BundleConfiguratorService.configureBundle(
                new List<RLM_AI_BundleConfiguratorService.ConfigRequest>{ req });
        System.assertEquals(1, results.size(), 'One result per request.');
        return results[0];
    }

    private static List<String> names(String name) {
        return new List<String>{ name };
    }

    @isTest
    static void addsAndRemovesInOneConfiguratorSession() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        RLM_AI_BundleConfiguratorService.ConfigResult result =
            run(request(names('Software Maintenance'), names('Database')), mock, new FakeSelector());

        System.assertEquals(true, result.isSuccess, result.message);
        System.assertEquals(QUOTE_ID, result.quoteId);
        System.assertEquals(
            new List<String>{ 'load-instance', 'get-instance', 'delete-nodes', 'add-nodes', 'save-instance', 'load-instance' }, mock.actions,
            'The bundle is read from get-instance; removals run before additions; the saved quote is reloaded for messages.');
        System.assert(mock.endpoints[0].startsWith('callout:RLM_ConfiguratorApi/'), 'Calls go through the Named Credential.');
        System.assertEquals(QUOTE_ID, mock.bodiesByAction.get('load-instance').get('transactionId'));
        System.assertEquals(CONTEXT_ID, mock.bodiesByAction.get('get-instance').get('contextId'));
        System.assertEquals(CONTEXT_ID, mock.bodiesByAction.get('save-instance').get('contextId'));

        List<Object> deleted = (List<Object>) mock.bodiesByAction.get('delete-nodes').get('deletedNodes');
        Map<String, Object> deletedNode = (Map<String, Object>) deleted[0];
        System.assertEquals(
            new List<Object>{ String.valueOf(QUOTE_ID), String.valueOf(CHILD_LINE_ID) }, (List<Object>) deletedNode.get('path'),
            'The line id comes from get-instance, not from the caller.');

        List<Object> added = (List<Object>) mock.bodiesByAction.get('add-nodes').get('addedNodes');
        System.assertEquals(2, added.size(), 'A line node and a relationship node.');
        Map<String, Object> lineNode = (Map<String, Object>) added[0];
        Map<String, Object> line = (Map<String, Object>) lineNode.get('addedObject');
        System.assertEquals(2, ((List<Object>) lineNode.get('path')).size());
        System.assertEquals('QuoteLineItem', line.get('businessObjectType'));
        System.assertEquals(String.valueOf(QUOTE_ID), line.get('SalesTransactionItemParent'));
        System.assertEquals(String.valueOf(NEW_PRODUCT_ID), line.get('Product'));
        System.assertEquals(String.valueOf(PBE_ID), line.get('PricebookEntry'));
        System.assertEquals(String.valueOf(PSM_ID), line.get('ProductSellingModel'));
        System.assertEquals(2, line.get('Quantity'), 'Uses the catalog default component quantity.');

        Map<String, Object> relationshipNode = (Map<String, Object>) added[1];
        Map<String, Object> relationship = (Map<String, Object>) relationshipNode.get('addedObject');
        System.assertEquals(3, ((List<Object>) relationshipNode.get('path')).size());
        System.assertEquals('QuoteLineRelationship', relationship.get('businessObjectType'));
        System.assertEquals(String.valueOf(BUNDLE_LINE_ID), relationship.get('MainItem'));
        System.assertEquals(line.get('id'), relationship.get('AssociatedItem'));
        System.assertEquals(String.valueOf(PRC_ID), relationship.get('ProductRelatedComponent'));
        System.assertEquals('IncludedInBundlePrice', relationship.get('AssociatedItemPricing'));
        System.assertEquals('Constant', relationship.get('AssociatedQuantScaleMethod'));
    }

    @isTest
    static void removeOnlySkipsAddNodes() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('database')), mock, new FakeSelector());
        System.assertEquals(true, result.isSuccess, result.message);
        System.assertEquals(
            new List<String>{ 'load-instance', 'get-instance', 'delete-nodes', 'save-instance', 'load-instance' }, mock.actions);
    }

    @isTest
    static void addOnlySkipsDeleteNodes() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        RLM_AI_BundleConfiguratorService.ConfigResult result =
            run(request(names(' Maintenance '), null), mock, new FakeSelector());
        System.assertEquals(true, result.isSuccess, result.message);
        System.assertEquals(
            new List<String>{ 'load-instance', 'get-instance', 'add-nodes', 'save-instance', 'load-instance' }, mock.actions);
        Map<String, Object> line = (Map<String, Object>) ((Map<String, Object>)
            ((List<Object>) mock.bodiesByAction.get('add-nodes').get('addedNodes'))[0]).get('addedObject');
        System.assertEquals(String.valueOf(NEW_PRODUCT_ID), line.get('Product'), 'A unique partial name resolves.');
    }

    @isTest
    static void bundleNameSelectsTheBundle() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        RLM_AI_BundleConfiguratorService.ConfigRequest req = request(names('Software Maintenance'), null);
        req.bundleProductName = 'complete solution';
        System.assertEquals(true, run(req, mock, new FakeSelector()).isSuccess);

        req.bundleProductName = 'Other Bundle';
        String message = run(req, new ConfiguratorMock(false), new FakeSelector()).message;
        System.assert(message.contains('is not a bundle on this quote') && message.contains('Complete Solution'), message);
    }

    @isTest
    static void defaultSellingModelWinsOverOtherOptions() {
        FakeSelector fake = new FakeSelector();
        fake.options.add((ProductSellingModelOption) JSON.deserialize(
            '{"Product2Id":"' + NEW_PRODUCT_ID + '","ProductSellingModelId":"' + PSM_ID_2 + '","IsDefault":false}',
            ProductSellingModelOption.class));
        RLM_AI_BundleConfiguratorService.ConfigResult result =
            run(request(names('Software Maintenance'), null), new ConfiguratorMock(false), fake);
        System.assertEquals(true, result.isSuccess, 'The default selling model wins over others: ' + result.message);
    }

    @isTest
    static void httpErrorOnAddStopsBeforeSave() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.failAction = 'add-nodes';
        RLM_AI_BundleConfiguratorService.ConfigResult result =
            run(request(names('Software Maintenance'), null), mock, new FakeSelector());

        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('HTTP 400') && result.message.contains('Bad node path'), result.message);
        System.assert(result.message.contains('No changes were saved'), result.message);
        System.assertEquals('ConfiguratorError', result.errorType);
        System.assert(!mock.actions.contains('save-instance'), 'Never save after a failure.');
    }

    @isTest
    static void featureDisabledErrorIsReadable() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.failAction = 'load-instance';
        mock.failStatus = 403;
        mock.failBody = '[{"errorCode":"FUNCTIONALITY_NOT_ENABLED","message":"not enabled for this user type or org"}]';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('not enabled'), result.message);
    }

    @isTest
    static void successFalseInBodyIsTreatedAsFailure() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.mutationBody = '{"success":false,"errors":[{"code":"CONTEXT_MUTATION_FAILED","message":"Node not found"}]}';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('Node not found'), result.message);
        System.assert(!mock.actions.contains('save-instance'));
    }

    @isTest
    static void errorLevelRuleMessageBlocksSave() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.mutationBody = '{"success":true,"errors":[],"configuratorMessages":{"0QL":'
            + '[{"messageType":"error","message":"Select at least one option."}]}}';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('Select at least one option.'), result.message);
        System.assert(!mock.actions.contains('save-instance'));
    }

    @isTest
    static void reloadMessagesIncludingBundleValidationAreReported() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.loadBody = '{"contextId":"' + CONTEXT_ID + '","success":true,"errors":[],"configuratorMessages":{"0QL":'
            + '[{"messageType":"warning","category":"bundlevalidation","message":"Select a minimum of 1 child products."},'
            + '{"messageType":"info","message":"Nitrogen isn&#39;t included."}]}}';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(true, result.isSuccess, result.message);
        System.assertEquals('load-instance', mock.actions[mock.actions.size() - 1], 'The saved quote is reloaded.');
        System.assert(result.message.contains('Configuration messages: Warning: Select a minimum of 1 child products.'), result.message);
        System.assert(result.message.contains('Info: Nitrogen isn\'t included.'), 'HTML entities are decoded: ' + result.message);
    }

    @isTest
    static void mutationWarningsAreNotReportedInSummary() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.deleteBody = '{"success":true,"errors":[],"configuratorMessages":{"0QL":'
            + '[{"messageType":"warning","message":"Choose 1 child product."}]}}';
        RLM_AI_BundleConfiguratorService.ConfigResult result =
            run(request(names('Software Maintenance'), names('Database')), mock, new FakeSelector());
        System.assertEquals(true, result.isSuccess, result.message);
        System.assert(!result.message.contains('Choose 1 child product.'),
            'Mutation deltas are not reported: ' + result.message);
    }

    @isTest
    static void malformedJsonResponseFails() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.loadBody = '<html>gateway error</html>';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('unreadable response'), result.message);
    }

    @isTest
    static void missingContextIdFails() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.loadBody = '{"success":true,"errors":[]}';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('contextId'), result.message);
        System.assertEquals(new List<String>{ 'load-instance' }, mock.actions);
    }

    @isTest
    static void calloutExceptionIsReported() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.throwOnSend = true;
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('Read timed out'), result.message);
    }

    @isTest
    static void emptyErrorBodyStillProducesMessage() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        mock.failAction = 'load-instance';
        mock.failStatus = 500;
        mock.failBody = '';
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(request(null, names('Database')), mock, new FakeSelector());
        System.assertEquals(false, result.isSuccess);
        System.assert(result.message.contains('HTTP 500'), result.message);
    }

    @isTest
    static void inputValidation() {
        ConfiguratorMock mock = new ConfiguratorMock(false);
        RLM_AI_BundleConfiguratorService.ConfigRequest missingQuote = request(null, names('Database'));
        missingQuote.quoteId = null;
        System.assert(run(missingQuote, mock, new FakeSelector()).message.contains('required'));
        System.assert(run(request(null, null), mock, new FakeSelector()).message.contains('at least one'));
        System.assert(run(request(new List<String>{ ' ' }, new List<String>()), mock, new FakeSelector())
            .message.contains('at least one'));
        System.assertEquals(0, mock.actions.size(), 'No callout for invalid input.');
    }

    @isTest
    static void dataValidation() {
        FakeSelector noQuote = new FakeSelector();
        noQuote.quoteFound = false;
        System.assert(run(request(null, names('Database')), new ConfiguratorMock(false), noQuote)
            .message.contains('quote was not found'));

        ConfiguratorMock mock = new ConfiguratorMock(false);
        String notInBundle = run(request(null, names('Gold Support')), mock, new FakeSelector()).message;
        System.assert(notInBundle.contains('not currently a component') && notInBundle.contains('Database'), notInBundle);

        FakeSelector notAllowed = new FakeSelector();
        notAllowed.componentAllowed = false;
        String unknown = run(request(names('Software Maintenance'), null), new ConfiguratorMock(false), notAllowed).message;
        System.assert(unknown.contains('not an allowed component') && unknown.contains('Software Training'), unknown);

        String ambiguous = run(request(names('Software'), null), new ConfiguratorMock(false), new FakeSelector()).message;
        System.assert(ambiguous.contains('matches several') && ambiguous.contains('Software Maintenance'), ambiguous);

        String alreadySelected = run(request(names('Software Maintenance'), null), new ConfiguratorMock(true), new FakeSelector())
            .message;
        System.assert(alreadySelected.contains('already selected'), alreadySelected);
    }

    @isTest
    static void instanceWithoutBundleOrData() {
        ConfiguratorMock noBundle = new ConfiguratorMock(false);
        noBundle.instanceBody = '{"transaction":{"SalesTransaction":[{"id":"' + QUOTE_ID + '","SalesTransactionItem":['
            + '{"id":"' + BUNDLE_LINE_ID + '","Product":"' + BUNDLE_PRODUCT_ID + '","ProductName":"Plain"}]}]}}';
        System.assert(run(request(null, names('Database')), noBundle, new FakeSelector()).message.contains('no bundle'));

        ConfiguratorMock empty = new ConfiguratorMock(false);
        empty.instanceBody = '{"errors":[]}';
        System.assert(run(request(null, names('Database')), empty, new FakeSelector()).message.contains('no quote data'));

        ConfiguratorMock twoBundles = new ConfiguratorMock(false);
        twoBundles.instanceBody = '{"transaction":{"SalesTransaction":[{"id":"' + QUOTE_ID + '","SalesTransactionItem":['
            + '{"id":"' + BUNDLE_LINE_ID + '","ProductName":"Bundle A"},'
            + '{"id":"' + OTHER_PRODUCT_ID + '","ProductName":"Bundle B"},'
            + '{"id":"' + CHILD_LINE_ID + '","ProductName":"Child 1","SalesTrxnItemRelationship":[{"MainItem":"' + BUNDLE_LINE_ID + '"}]},'
            + '{"id":"' + NEW_PRODUCT_ID + '","ProductName":"Child 2","SalesTrxnItemRelationship":[{"MainItem":"' + OTHER_PRODUCT_ID + '"}]}'
            + ']}]}}';
        String message = run(request(null, names('Child 1')), twoBundles, new FakeSelector()).message;
        System.assert(message.contains('several bundles') && message.contains('Bundle A'), message);
    }

    @isTest
    static void removingAndReAddingTheSameProductIsAllowed() {
        RLM_AI_BundleConfiguratorService.ConfigResult result = run(
            request(names('Software Maintenance'), names('Software Maintenance')),
            new ConfiguratorMock(true), new FakeSelector());
        System.assertEquals(true, result.isSuccess, result.message);
    }

    @isTest
    static void pricingValidation() {
        ConfiguratorMock mock = new ConfiguratorMock(false);

        FakeSelector noOptions = new FakeSelector();
        noOptions.options = new List<ProductSellingModelOption>();
        System.assert(run(request(names('Software Maintenance'), null), mock, noOptions).message.contains('no selling model'));

        FakeSelector ambiguous = new FakeSelector();
        ambiguous.options = new List<ProductSellingModelOption>{
            (ProductSellingModelOption) JSON.deserialize(
                '{"Product2Id":"' + NEW_PRODUCT_ID + '","ProductSellingModelId":"' + PSM_ID + '","IsDefault":false}',
                ProductSellingModelOption.class),
            (ProductSellingModelOption) JSON.deserialize(
                '{"Product2Id":"' + NEW_PRODUCT_ID + '","ProductSellingModelId":"' + PSM_ID_2 + '","IsDefault":false}',
                ProductSellingModelOption.class)
        };
        System.assert(run(request(names('Software Maintenance'), null), mock, ambiguous).message.contains('none is the default'));

        FakeSelector noPricebook = new FakeSelector();
        noPricebook.hasPricebook = false;
        System.assert(run(request(names('Software Maintenance'), null), mock, noPricebook).message.contains('no price book'));

        FakeSelector noPrice = new FakeSelector();
        noPrice.entries = new List<PricebookEntry>();
        System.assert(run(request(names('Software Maintenance'), null), mock, noPrice).message.contains('no active price'));

        System.assert(!mock.actions.contains('add-nodes'), 'Pricing validation fails before any mutation.');
    }

    @isTest
    static void nullRequestListReturnsEmptyList() {
        System.assertEquals(0, RLM_AI_BundleConfiguratorService.configureBundle(null).size());
    }

    @isTest
    static void extractMessagesToleratesUnexpectedShapes() {
        System.assertEquals(0, RLM_AI_ConfiguratorApiClient.extractMessages(null, false).size());
        System.assertEquals(0, RLM_AI_ConfiguratorApiClient.extractMessages(new Map<String, Object>(), false).size());
        Map<String, Object> odd = new Map<String, Object>{
            'configuratorMessages' => new Map<String, Object>{
                'a' => 'not a list',
                'b' => new List<Object>{ 'not a map', new Map<String, Object>{ 'messageType' => 'warning' } }
            }
        };
        System.assertEquals(0, RLM_AI_ConfiguratorApiClient.extractMessages(odd, false).size());
    }

    @isTest
    static void selectorQuoteQueryRuns() {
        RLM_AI_BundleConfiguratorSelector real = new RLM_AI_BundleConfiguratorSelector();
        System.assertEquals(null, real.getQuote(QUOTE_ID));
        RLM_AI_ProductConfigTestDataFactory.QuoteFixture fixture =
            RLM_AI_ProductConfigTestDataFactory.createQuoteFixture('Bundle Selector Product');
        System.assertNotEquals(null, real.getQuote(fixture.quoteId));
    }

    @isTest
    static void selectorCatalogQueriesRun() {
        RLM_AI_BundleConfiguratorSelector real = new RLM_AI_BundleConfiguratorSelector();
        System.assert(real.getComponents(BUNDLE_PRODUCT_ID, new Set<Id>{ NEW_PRODUCT_ID }).isEmpty());
        System.assert(real.getBundleComponents(BUNDLE_PRODUCT_ID).isEmpty());
        System.assert(real.getSellingModelOptions(new Set<Id>{ NEW_PRODUCT_ID }).isEmpty());
        System.assert(real.getPricebookEntries(PRICEBOOK_ID, 'USD', new Set<Id>{ NEW_PRODUCT_ID }).isEmpty());
    }
}

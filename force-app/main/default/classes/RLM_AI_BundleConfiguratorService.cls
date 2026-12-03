/**
 * Invocable service that selects (adds) or deselects (removes) component lines
 * inside an existing product bundle on a Quote, using the Revenue Cloud
 * Headless Configurator Connect REST APIs.
 *
 * The caller (an agent) passes NAMES only. The bundle, its current components and
 * their record Ids are read from the configurator itself, so the model never has to
 * produce or look up a record Id:
 *   load-instance -> get-instance -> delete-nodes (if any) -> add-nodes (if any) -> save-instance
 * Nothing is persisted until save-instance succeeds. Removals run before additions so
 * a replacement in a bounded component group is never evaluated in an over-limit state.
 *
 * Payload shapes were verified live against a 264 org:
 *  - get-instance lists every quote line as transaction.SalesTransaction[0].SalesTransactionItem
 *    (id, Product, ProductName); a component carries SalesTrxnItemRelationship whose
 *    MainItem is the bundle line id.
 *  - delete-nodes path is the flat [quoteId, childLineId]; the relationship is removed with the line.
 *  - add-nodes sends a QuoteLineItem node (path [quoteId, ref]) whose
 *    SalesTransactionItemParent is the QUOTE id, plus a QuoteLineRelationship node
 *    (path [quoteId, ref, relRef]) whose MainItem is the bundle line and which carries
 *    ProductRelatedComponent.
 *
 * The configurator is stateless: removing a component and adding it back creates a new line.
 * Only direct components of the bundle are supported.
 */
public with sharing class RLM_AI_BundleConfiguratorService {

    private static final Integer CALLOUTS_PER_REQUEST = 6;
    private static final String BO_QUOTE_LINE = 'QuoteLineItem';
    private static final String BO_QUOTE_LINE_RELATIONSHIP = 'QuoteLineRelationship';
    private static final String PRICING_INCLUDED = 'IncludedInBundlePrice';
    private static final String PRICING_NOT_INCLUDED = 'NotIncludedInBundlePrice';
    private static final String DEFAULT_SCALE_METHOD = 'Proportional';

    /** Test hook: replace to supply in-memory catalog data. */
    @TestVisible
    private static RLM_AI_BundleConfiguratorSelector selector = new RLM_AI_BundleConfiguratorSelector();

    /** Raised internally for validation and configurator failures; converted to a ConfigResult. */
    private class BundleConfigurationException extends Exception {}

    /** Input for one bundle change. Everything is identified by name. */
    public class ConfigRequest {
        @InvocableVariable(required=true label='Quote ID'
            description='18-character Id of the Quote (starts with 0Q0).')
        public Id quoteId;

        @InvocableVariable(required=false label='Bundle Product Name'
            description='Name of the bundle product on the quote (for example "QuantumBit Complete Solution"). Optional when the quote has a single bundle.')
        public String bundleProductName;

        @InvocableVariable(required=false label='Component Product Names to Add'
            description='Names of components to select, as the user said them (for example "Software Maintenance"). Matched against the bundle\'s allowed components.')
        public List<String> componentProductNamesToAdd;

        @InvocableVariable(required=false label='Component Product Names to Remove'
            description='Names of components currently in the bundle to deselect, as the user said them.')
        public List<String> componentProductNamesToRemove;
    }

    /** Outcome of one bundle change; isSuccess is true only after the save succeeds. */
    public class ConfigResult {
        @InvocableVariable(label='Is Success'
            description='True only when the changes were saved. False means nothing was saved.')
        public Boolean isSuccess;

        @InvocableVariable(label='Message'
            description='Plain-language outcome or error, including any configuration rule warnings.')
        public String message;

        @InvocableVariable(label='Quote ID')
        public Id quoteId;

        @InvocableVariable(label='Error Type')
        public String errorType;

        public ConfigResult() {
            this.isSuccess = false;
        }
    }

    /** A named record read from the configurator or the catalog. */
    private class NamedRef {
        Id id;
        Id productId;
        String name;
        Map<String, Object> raw;
    }

    /** Everything resolved before the first mutation. */
    private class Plan {
        Quote quote;
        NamedRef bundle;
        List<NamedRef> children = new List<NamedRef>();
        List<Id> lineIdsToRemove = new List<Id>();
        List<ProductRelatedComponent> componentsToAdd = new List<ProductRelatedComponent>();
        Map<Id, Id> sellingModelByProduct = new Map<Id, Id>();
        Map<Id, PricebookEntry> priceByProduct = new Map<Id, PricebookEntry>();
    }

    /**
     * Applies component selections and deselections to a bundle on a quote.
     *
     * @param requests One request per bundle change
     * @return One result per request, in the same order
     */
    @InvocableMethod(
        label='Configure Bundle Components on Quote'
        description='Connects to Revenue Cloud Headless Configurator APIs to load an instance, add or remove component options on a bundle, and commit changes. Components are identified by name.'
        category='Revenue Cloud'
        callout=true
    )
    public static List<ConfigResult> configureBundle(List<ConfigRequest> requests) {
        List<ConfigResult> results = new List<ConfigResult>();
        if (requests == null) {
            return results;
        }
        for (ConfigRequest request : requests) {
            results.add(configure(request));
        }
        return results;
    }

    private static ConfigResult configure(ConfigRequest request) {
        ConfigResult result = new ConfigResult();
        try {
            validate(request);
            result.quoteId = request.quoteId;
            if (Limits.getLimitCallouts() - Limits.getCallouts() < CALLOUTS_PER_REQUEST) {
                throw new BundleConfigurationException(
                    'Too many bundle changes were requested at once. Submit them in smaller batches.');
            }
            result.message = execute(request);
            result.isSuccess = true;
        } catch (BundleConfigurationException e) {
            result.message = e.getMessage() + ' No changes were saved.';
            result.errorType = 'ValidationError';
        } catch (RLM_AI_ConfiguratorApiClient.ConfiguratorApiException e) {
            result.message = e.getMessage() + ' No changes were saved.';
            result.errorType = 'ConfiguratorError';
        } catch (QueryException e) {
            result.message = 'You do not have access to the data needed to change this bundle: ' + e.getMessage();
            result.errorType = e.getTypeName();
        }
        return result;
    }

    private static Boolean hasEntries(List<String> names) {
        if (names != null) {
            for (String name : names) {
                if (String.isNotBlank(name)) {
                    return true;
                }
            }
        }
        return false;
    }

    private static void validate(ConfigRequest request) {
        if (request == null || request.quoteId == null) {
            throw new BundleConfigurationException('Quote ID is required.');
        }
        if (!hasEntries(request.componentProductNamesToAdd) && !hasEntries(request.componentProductNamesToRemove)) {
            throw new BundleConfigurationException('Specify at least one component to add or remove.');
        }
    }

    private static String execute(ConfigRequest request) {
        Map<String, Object> options = new Map<String, Object>{
            'executePricing' => true,
            'executeConfigurationRules' => true,
            'addDefaultConfiguration' => false
        };
        Map<String, Object> loaded = RLM_AI_ConfiguratorApiClient.post(
            'load-instance',
            new Map<String, Object>{ 'transactionId' => request.quoteId, 'configuratorOptions' => options });
        String contextId = (String) loaded.get('contextId');
        if (String.isBlank(contextId)) {
            throw new RLM_AI_ConfiguratorApiClient.ConfiguratorApiException(
                'The configurator did not return a session (contextId).');
        }
        Map<String, Object> instance = RLM_AI_ConfiguratorApiClient.post(
            'get-instance', new Map<String, Object>{ 'contextId' => contextId });

        Plan plan = buildPlan(request, instance);

        // Mutation responses only carry the messages their own change raised, so they are used to
        // block the save on errors. The messages shown to the user come from reloading the saved quote.
        if (!plan.lineIdsToRemove.isEmpty()) {
            checkMessages(RLM_AI_ConfiguratorApiClient.post('delete-nodes', new Map<String, Object>{
                'contextId' => contextId,
                'configuratorOptions' => options,
                'deletedNodes' => buildDeletedNodes(request.quoteId, plan.lineIdsToRemove)
            }));
        }
        if (!plan.componentsToAdd.isEmpty()) {
            checkMessages(RLM_AI_ConfiguratorApiClient.post('add-nodes', new Map<String, Object>{
                'contextId' => contextId,
                'configuratorOptions' => options,
                'addedNodes' => buildAddedNodes(request, plan)
            }));
        }
        RLM_AI_ConfiguratorApiClient.post('save-instance', new Map<String, Object>{ 'contextId' => contextId });

        String summary = 'Saved changes to ' + plan.bundle.name + ': removed ' + plan.lineIdsToRemove.size()
            + ' and added ' + plan.componentsToAdd.size() + ' component(s).';

        // Reloading the saved quote reports every standing message, including bundle validation
        // (component group min/max) that runConfigRules does not return. It must run before the
        // reprice: no callout is allowed after the reprice's DML.
        Set<String> messages = new Set<String>(RLM_AI_ConfiguratorApiClient.describeMessages(
            RLM_AI_ConfiguratorApiClient.post('load-instance', new Map<String, Object>{
                'transactionId' => request.quoteId,
                'configuratorOptions' => new Map<String, Object>{
                    'executePricing' => false,
                    'executeConfigurationRules' => true,
                    'addDefaultConfiguration' => false
                }
            })));

        String pricingError = reprice(request.quoteId);
        if (pricingError != null) {
            summary += ' The change is saved, but repricing the quote failed: ' + pricingError;
        }

        // Adds product suggestions; messages already reported by the reload are not repeated.
        List<String> ruleMessages = RLM_AI_ConfigRuleMessages.forQuote(request.quoteId);
        messages.addAll(ruleMessages);
        return messages.isEmpty()
            ? summary
            : summary + ' ' + RLM_AI_ConfigRuleMessages.MESSAGES_LABEL + ' ' + String.join(new List<String>(messages), ' | ');
    }

    // ---- Plan: read the bundle from get-instance, validate against the catalog ----

    private static Plan buildPlan(ConfigRequest request, Map<String, Object> instance) {
        Plan plan = new Plan();
        plan.quote = selector.getQuote(request.quoteId);
        if (plan.quote == null) {
            throw new BundleConfigurationException('The quote was not found or is not accessible.');
        }
        List<NamedRef> lines = readLines(instance);
        Map<Id, List<NamedRef>> childrenByBundle = readChildren(instance, lines);
        plan.bundle = pickBundle(lines, childrenByBundle.keySet(), request.bundleProductName);
        plan.children = childrenByBundle.get(plan.bundle.id);

        Set<Id> removeIds = new Set<Id>();
        for (String name : request.componentProductNamesToRemove ?? new List<String>()) {
            if (String.isNotBlank(name)) {
                removeIds.add(matchByName(plan.children, name.trim(),
                    'is not currently a component of ' + plan.bundle.name).id);
            }
        }
        plan.lineIdsToRemove.addAll(removeIds);

        if (hasEntries(request.componentProductNamesToAdd)) {
            resolveAdditions(plan, request.componentProductNamesToAdd);
        }
        return plan;
    }

    private static List<NamedRef> readLines(Map<String, Object> instance) {
        List<NamedRef> lines = new List<NamedRef>();
        Map<String, Object> transactionNode = (Map<String, Object>) instance.get('transaction');
        List<Object> headers = transactionNode == null ? null : (List<Object>) transactionNode.get('SalesTransaction');
        if (headers == null || headers.isEmpty()) {
            throw new BundleConfigurationException('The configurator returned no quote data.');
        }
        List<Object> items = (List<Object>) ((Map<String, Object>) headers[0]).get('SalesTransactionItem');
        for (Object raw : items ?? new List<Object>()) {
            Map<String, Object> item = (Map<String, Object>) raw;
            NamedRef line = new NamedRef();
            line.id = (String) item.get('id');
            line.productId = (String) item.get('Product');
            line.name = (String) item.get('ProductName');
            line.raw = item;
            lines.add(line);
        }
        return lines;
    }

    /** Groups lines by the bundle line named in their relationship's MainItem. */
    private static Map<Id, List<NamedRef>> readChildren(Map<String, Object> instance, List<NamedRef> lines) {
        Map<Id, List<NamedRef>> childrenByBundle = new Map<Id, List<NamedRef>>();
        for (NamedRef line : lines) {
            for (Object rawRel : (List<Object>) (line.raw.get('SalesTrxnItemRelationship') ?? new List<Object>())) {
                String mainItem = (String) ((Map<String, Object>) rawRel).get('MainItem');
                if (String.isNotBlank(mainItem)) {
                    Id bundleId = mainItem;
                    if (!childrenByBundle.containsKey(bundleId)) {
                        childrenByBundle.put(bundleId, new List<NamedRef>());
                    }
                    childrenByBundle.get(bundleId).add(line);
                }
            }
        }
        return childrenByBundle;
    }

    private static NamedRef pickBundle(List<NamedRef> lines, Set<Id> bundleIds, String bundleName) {
        List<NamedRef> bundles = new List<NamedRef>();
        for (NamedRef line : lines) {
            if (bundleIds.contains(line.id)) {
                bundles.add(line);
            }
        }
        if (bundles.isEmpty()) {
            throw new BundleConfigurationException('This quote has no bundle with components.');
        }
        if (String.isBlank(bundleName)) {
            if (bundles.size() == 1) {
                return bundles[0];
            }
            throw new BundleConfigurationException('The quote has several bundles. Specify which one: '
                + nameList(bundles) + '.');
        }
        return matchByName(bundles, bundleName.trim(), 'is not a bundle on this quote');
    }

    /** Exact name (case-insensitive) first, otherwise a single partial match; otherwise an error listing choices. */
    private static NamedRef matchByName(List<NamedRef> candidates, String name, String missingSuffix) {
        List<NamedRef> partial = new List<NamedRef>();
        for (NamedRef candidate : candidates) {
            if (candidate.name == null) {
                continue;
            }
            if (candidate.name.equalsIgnoreCase(name)) {
                return candidate;
            }
            if (candidate.name.containsIgnoreCase(name)) {
                partial.add(candidate);
            }
        }
        if (partial.size() == 1) {
            return partial[0];
        }
        String problem = partial.isEmpty() ? missingSuffix : 'matches several options';
        throw new BundleConfigurationException('"' + name + '" ' + problem + '. Choose one of: '
            + nameList(partial.isEmpty() ? candidates : partial) + '.');
    }

    private static String nameList(List<NamedRef> refs) {
        Set<String> names = new Set<String>();
        for (NamedRef ref : refs) {
            if (ref.name != null) {
                names.add(ref.name);
            }
        }
        return String.join(new List<String>(names), ', ');
    }

    private static void resolveAdditions(Plan plan, List<String> names) {
        List<NamedRef> catalog = new List<NamedRef>();
        Map<Id, ProductRelatedComponent> componentByProduct = new Map<Id, ProductRelatedComponent>();
        for (ProductRelatedComponent component : selector.getBundleComponents(plan.bundle.productId)) {
            NamedRef ref = new NamedRef();
            ref.id = component.ChildProductId;
            ref.name = component.ChildProduct?.Name;
            catalog.add(ref);
            componentByProduct.put(component.ChildProductId, component);
        }
        Set<Id> remainingProductIds = new Set<Id>();
        for (NamedRef child : plan.children) {
            if (!plan.lineIdsToRemove.contains(child.id)) {
                remainingProductIds.add(child.productId);
            }
        }
        Set<Id> addProductIds = new Set<Id>();
        for (String name : names) {
            if (String.isBlank(name)) {
                continue;
            }
            NamedRef match = matchByName(catalog, name.trim(), 'is not an allowed component of ' + plan.bundle.name);
            if (remainingProductIds.contains(match.id)) {
                throw new BundleConfigurationException(match.name + ' is already selected in this bundle.');
            }
            addProductIds.add(match.id);
        }
        // The partial component list carries only names; reload the full definitions for the chosen products.
        for (ProductRelatedComponent component : selector.getComponents(plan.bundle.productId, addProductIds)) {
            plan.componentsToAdd.add(component);
        }
        resolveSellingModels(plan, addProductIds, componentByProduct);
        resolvePrices(plan, componentByProduct);
    }

    private static void resolveSellingModels(
        Plan plan, Set<Id> productIds, Map<Id, ProductRelatedComponent> componentByProduct
    ) {
        Map<Id, List<ProductSellingModelOption>> optionsByProduct = new Map<Id, List<ProductSellingModelOption>>();
        for (ProductSellingModelOption option : selector.getSellingModelOptions(productIds)) {
            if (!optionsByProduct.containsKey(option.Product2Id)) {
                optionsByProduct.put(option.Product2Id, new List<ProductSellingModelOption>());
            }
            optionsByProduct.get(option.Product2Id).add(option);
        }
        for (Id productId : productIds) {
            String productName = componentByProduct.get(productId).ChildProduct?.Name;
            List<ProductSellingModelOption> options = optionsByProduct.get(productId);
            if (options == null || options.isEmpty()) {
                throw new BundleConfigurationException(productName + ' has no selling model.');
            }
            Id sellingModelId = pickSellingModel(options);
            if (sellingModelId == null) {
                throw new BundleConfigurationException(
                    productName + ' has several selling models and none is the default.');
            }
            plan.sellingModelByProduct.put(productId, sellingModelId);
        }
    }

    private static Id pickSellingModel(List<ProductSellingModelOption> options) {
        for (ProductSellingModelOption option : options) {
            if (option.IsDefault == true) {
                return option.ProductSellingModelId;
            }
        }
        return options.size() == 1 ? options[0].ProductSellingModelId : null;
    }

    private static void resolvePrices(Plan plan, Map<Id, ProductRelatedComponent> componentByProduct) {
        Quote quote = plan.quote;
        if (quote.Pricebook2Id == null) {
            throw new BundleConfigurationException('The quote has no price book.');
        }
        String currencyCode = UserInfo.isMultiCurrencyOrganization() ? (String) quote.get('CurrencyIsoCode') : null;
        List<PricebookEntry> entries = selector.getPricebookEntries(
            quote.Pricebook2Id, currencyCode, plan.sellingModelByProduct.keySet());
        for (PricebookEntry entry : entries) {
            if (plan.sellingModelByProduct.get(entry.Product2Id) == entry.ProductSellingModelId) {
                plan.priceByProduct.put(entry.Product2Id, entry);
            }
        }
        for (Id productId : plan.sellingModelByProduct.keySet()) {
            if (!plan.priceByProduct.containsKey(productId)) {
                throw new BundleConfigurationException(
                    componentByProduct.get(productId).ChildProduct?.Name
                    + ' has no active price for this quote\'s price book and currency.');
            }
        }
    }

    /**
     * save-instance persists the lines but not the pricing computed in the configurator session
     * (new lines keep null net prices), so the saved quote is repriced through Place Sales Transaction.
     *
     * @return null on success, otherwise a readable error
     */
    private static String reprice(Id quoteId) {
        try {
            List<RevSalesTrxn.RecordWithReferenceRequest> nodes = new List<RevSalesTrxn.RecordWithReferenceRequest>{
                new RevSalesTrxn.RecordWithReferenceRequest(
                    'refQuote', new RevSalesTrxn.RecordResource(Quote.getSobjectType(), 'PATCH', quoteId))
            };
            RevSalesTrxn.PlaceSalesTransactionResponse response = RevSalesTrxn.PlaceSalesTransactionExecutor.execute(
                new RevSalesTrxn.GraphRequest('repriceQuote', nodes),
                RevSalesTrxn.PricingPreferenceEnum.FORCE,
                RevSalesTrxn.ConfigurationExecutionEnum.SKIP,
                new RevSalesTrxn.ConfigurationOptionsInput(),
                null);
            return response.isSuccess ? null : JSON.serialize(response.errorResponse);
        } catch (Exception e) {
            return e.getMessage();
        }
    }

    /** Blocks the save on error-level rule messages. */
    private static void checkMessages(Map<String, Object> response) {
        List<String> errors = RLM_AI_ConfiguratorApiClient.extractMessages(response, true);
        if (!errors.isEmpty()) {
            throw new BundleConfigurationException('Configuration rules rejected the change: ' + String.join(errors, ' '));
        }
    }

    private static List<Map<String, Object>> buildDeletedNodes(Id quoteId, List<Id> lineIds) {
        List<Map<String, Object>> nodes = new List<Map<String, Object>>();
        for (Id lineId : lineIds) {
            nodes.add(new Map<String, Object>{ 'path' => new List<String>{ quoteId, lineId } });
        }
        return nodes;
    }

    private static List<Map<String, Object>> buildAddedNodes(ConfigRequest request, Plan plan) {
        List<Map<String, Object>> nodes = new List<Map<String, Object>>();
        for (ProductRelatedComponent component : plan.componentsToAdd) {
            Id productId = component.ChildProductId;
            String lineRef = newReference();
            String relationshipRef = newReference();
            nodes.add(new Map<String, Object>{
                'path' => new List<String>{ request.quoteId, lineRef },
                'addedObject' => new Map<String, Object>{
                    'id' => lineRef,
                    'SalesTransactionItemSource' => lineRef,
                    'SalesTransactionItemParent' => request.quoteId,
                    'PricebookEntry' => plan.priceByProduct.get(productId).Id,
                    'ProductSellingModel' => plan.sellingModelByProduct.get(productId),
                    'UnitPrice' => plan.priceByProduct.get(productId).UnitPrice,
                    'Quantity' => defaultQuantity(component),
                    'Product' => productId,
                    'businessObjectType' => BO_QUOTE_LINE
                }
            });
            nodes.add(new Map<String, Object>{
                'path' => new List<String>{ request.quoteId, lineRef, relationshipRef },
                'addedObject' => new Map<String, Object>{
                    'id' => relationshipRef,
                    'MainItem' => plan.bundle.id,
                    'AssociatedItem' => lineRef,
                    'ProductRelatedComponent' => component.Id,
                    'ProductRelationshipType' => component.ProductRelationshipTypeId,
                    'AssociatedItemPricing' => component.DoesBundlePriceIncludeChild == true
                        ? PRICING_INCLUDED : PRICING_NOT_INCLUDED,
                    'AssociatedQuantScaleMethod' => component.QuantityScaleMethod ?? DEFAULT_SCALE_METHOD,
                    'businessObjectType' => BO_QUOTE_LINE_RELATIONSHIP
                }
            });
        }
        return nodes;
    }

    /**
     * Uses the catalog's default component quantity, falling back to 1.
     *
     * @param component Component definition
     * @return Quantity for the new line
     */
    private static Decimal defaultQuantity(ProductRelatedComponent component) {
        return component.Quantity != null && component.Quantity > 0 ? component.Quantity : 1;
    }

    /**
     * @return Client-side placeholder id for a node that does not exist yet
     */
    private static String newReference() {
        return 'ref_' + UUID.randomUUID().toString().replace('-', '_');
    }
}

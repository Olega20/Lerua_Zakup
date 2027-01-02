# Implementation plan
1. Reproduce in real SQLite products and InventoryCatalogScreen; failing same fixture for negative stock, supplier and scope picker. Confirm inventory existing positive test.
2. Extract normalized prefix query; preserve direct code/article match and metadata, not internal IDs. Unit tests for reordered terms, Cyrillic case/ё, whitespace and negative tokens.
3. Use matcher in products, negative/misplaced stock, suppliers, inventory, scope picker and supplier dialog; filter remote multiword bounded candidates; merge local supplier results and preserve selection and retry states. Calendar uses products; other text inputs are not searches.
4. Check async clear and UI routing, real local data fixtures, full regression, analyzer and git diff. Version 1.2.69+84; detached checkpoint only, no APK or publication.

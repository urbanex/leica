global with sharing class SOQLHelper {
    global enum FilterOperator { EQUAL, NOT_EQUAL, LESS_THAN, GREATER_THAN, LESS_OR_EQUAL, GREATER_OR_EQUAL, WITHIN, NOT_IN, MATCH, INCLUDES, EXCLUDES }
    
    global static String toSoqlOperator(FilterOperator op) {
        switch on op {
            when EQUAL            { return '='; }
            when NOT_EQUAL        { return '!='; }
            when GREATER_THAN     { return '>'; }
            when LESS_THAN        { return '<'; }
            when GREATER_OR_EQUAL { return '>='; }
            when LESS_OR_EQUAL    { return '<='; }
            when WITHIN           { return 'IN'; }
            when NOT_IN           { return 'NOT IN'; }
            when MATCH            { return 'LIKE'; }
            when INCLUDES         { return 'INCLUDES'; }
            when EXCLUDES         { return 'EXCLUDES'; }
            when else             { return ''; }
        }
    }
    
    global static String getOperatorLabel(FilterOperator op) {
        switch on op {
            when EQUAL            { return 'equal'; }
            when NOT_EQUAL        { return 'not equal'; }
            when GREATER_THAN     { return 'greater than'; }
            when LESS_THAN        { return 'less than'; }
            when GREATER_OR_EQUAL { return 'greater than or equal to'; }
            when LESS_OR_EQUAL    { return 'less than or equal to'; }
            when WITHIN           { return 'in'; }
            when NOT_IN           { return 'not in'; }
            when MATCH            { return 'like'; }
            when INCLUDES         { return 'includes'; }
            when EXCLUDES         { return 'excludes'; }
            when else             { return ''; }
        }
    }
    
    global class Condition {
        public Integer index;
        public String fieldName;
        public String operator;
        public String value;
    }
    
    global class FilterDefinition {
        public List<Condition> conditions;
        public String logicMode;        // AND / OR / CUSTOM
        public String customExpression; // "1 AND 2 OR 3"//
    }
    
    public static String toWhereClause(String jsonInput) {
        FilterDefinition def = (FilterDefinition) JSON.deserialize(jsonInput, FilterDefinition.class);
        if (def == null || def.conditions == null || def.conditions.isEmpty()) {
            return '';
        }
        
        Map<Integer, String> condMap = new Map<Integer, String>();
        for (Condition c : def.conditions) {
            String built = buildCondition(c);
            condMap.put(c.index, built);
        }
        
        if (def.logicMode == 'CUSTOM' && String.isNotBlank(def.customExpression)) {
            String expr = def.customExpression;
            for (Integer idx : condMap.keySet()) {
                expr = expr.replace(String.valueOf(idx), condMap.get(idx));
            }
            return expr;
        }
        
        return String.join(condMap.values(), ' ' + def.logicMode + ' ');
    }
    
    private static String buildCondition(Condition c) {
        if (c == null || String.isBlank(c.fieldName)) {
            return '';
        }

        String op = toSoqlOperator(FilterOperator.valueOf(c.operator));

        // IN / NOT IN
        if (c.operator == FilterOperator.WITHIN.name() || c.operator == FilterOperator.NOT_IN.name()) {
            List<String> items = splitListValues(c.value);
            if (items.isEmpty()) {
                return '';
            }
            List<String> quoted = new List<String>();
            for (String item : items) {
                quoted.add('\'' + escapeSoqlString(item) + '\'');
            }
            return c.fieldName + ' ' + op + ' (' + String.join(quoted, ', ') + ')';
        }

        // LIKE
        if (c.operator == FilterOperator.MATCH.name()) {
            String safe = escapeSoqlString(c.value);
            return '(' + c.fieldName + ' LIKE \'' + safe + '\')';
        }

        // EQUAL, NOT_EQUAL, GREATER, LESS itd.
        String safeVal = escapeSoqlString(c.value);
        return '(' + c.fieldName + ' ' + op + ' \'' + safeVal + '\')';
    }
    
    private static List<String> splitListValues(String raw) {
        List<String> out = new List<String>();
        if (String.isBlank(raw)) {
            return out;
        }
        for (String token : raw.split('[,;]')) {
            String t = token == null ? '' : token.trim();
            if (t != '') {
                out.add(t);
            }
        }
        return out;
    }
    
    // ===== ESCAPE =====
    private static String escapeSoqlString(String s) {
        if (s == null) {
            return '';
        }
        return s.replace('\'', '\\\'');
    }
  
}
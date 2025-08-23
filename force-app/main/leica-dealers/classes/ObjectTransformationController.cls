global with sharing class ObjectTransformationController {
    private static final Map<String, Schema.DescribeSObjectResult> objResultMap = new Map<String, Schema.DescribeSObjectResult>();
    private static Schema.DescribeSObjectResult describeSObjResult(String sObjectName) {
        if (!objResultMap.containsKey(sObjectName)) {
            objResultMap.put(sObjectName, Schema.getGlobalDescribe().get(sObjectName).getDescribe());
        }
        return objResultMap.get(sObjectName);
    }
    
    @AuraEnabled(Cacheable=true)
    global static ObjectTransformationDTO loadTransformationDetails(Id recId) {
        ObjectTransformationDTO data = new ObjectTransformationDTO();

        data.sourceObjectOptions = getSObjectOptions();
        data.targetObjectOptions = data.sourceObjectOptions;
        data.fieldTransformations = new List<FieldTransformationData>();
        
        Object_Transformation__c rec;
        if (recId != null) {
            rec = [
                SELECT Id, Name, Source_SObject_Name__c, Target_SObject_Name__c, Criteria__c,
                       (SELECT Id, Source_Field_Name__c, Target_Field_Name__c, Target_Field_Value__c, Match_Target_Lookup_By_Field__c
                       FROM Field_Transformations__r)
                FROM Object_Transformation__c
                WHERE Id = :recId
                LIMIT 1
            ];
            data.record = rec;
            data.criteriaFieldOptions = buildSelectOptionsWithRelationDuplicates(rec.Source_SObject_Name__c);
            data.filterDefinition = (SOQLHelper.FilterDefinition) JSON.deserialize(rec.Criteria__c, SOQLHelper.FilterDefinition.class);
            
            for (Field_Transformation__c ft : rec.Field_Transformations__r) {
                FieldTransformationData ftdto = new FieldTransformationData();
                ftdto.record = ft;
                ftdto.availableSourceFields = buildSourceFieldOptions(rec.Source_SObject_Name__c, ft.Source_Field_Name__c);
                ftdto.availableTargetFields = buildTargetFieldOptions(rec.Target_SObject_Name__c);
                ftdto.lookupTransformation = String.isNotBlank(ft.Match_Target_Lookup_By_Field__c);
                ftdto.fixedTargetValue = String.isNotBlank(ft.Target_Field_Value__c);
                data.fieldTransformations.add(ftdto);
            }
        }
        data.criteriaOperatorOptions = new List<SelectOption>();
        for (SOQLHelper.FilterOperator operator : SOQLHelper.FilterOperator.values()) {
            data.criteriaOperatorOptions.add(new SelectOption(operator.name(), SOQLHelper.getOperatorLabel(operator)));
        }
        return data;
    }

    //relationsFieldsOptionsUpdate
    @AuraEnabled(Cacheable=true)
    global static List<SourceFieldOption> getSourceFieldOptions(String rootSObject, String relationshipPath) {
        return buildSourceFieldOptions(rootSObject, relationshipPath);
    }
    
    // Zapis
    @AuraEnabled
    global static Map<String, Object> saveRec(Object_Transformation__c rec, List<SObject> fields, List<Id> fieldIdsToDelete) {
        Map<String, Object> result = new Map<String, Object>{ 'success' => true };
        try {
            upsert rec;

            List<Field_Transformation__c> ins = new List<Field_Transformation__c>();
            List<Field_Transformation__c> upd = new List<Field_Transformation__c>();
            for (SObject so : fields) {
                Field_Transformation__c ft = (Field_Transformation__c) so;
                if (ft.Object_Transformation__c == null) ft.Object_Transformation__c = rec.Id;
                if (ft.Id == null) ins.add(ft); else upd.add(ft);
            }
            if (!ins.isEmpty()) insert ins;
            if (!upd.isEmpty()) update upd;

            if (fieldIdsToDelete != null && !fieldIdsToDelete.isEmpty()) {
                delete [SELECT Id FROM Field_Transformation__c WHERE Id IN :fieldIdsToDelete];
            }
        } catch (Exception e) {
            result.put('success', false);
            result.put('error', e.getMessage());
            result.put('stackTrace', e.getStackTraceString());
        }
        return result;
    }

    // Usunięcie
    @AuraEnabled
    global static Map<String, Object> deleteTransformation(Id recId) {
        delete [SELECT Id FROM Object_Transformation__c WHERE Id = :recId];
        return new Map<String, Object>{ 'success' => true };
    }

    // =========================
    // HELPERY
    // =========================

    private static List<SelectOption> getSObjectOptions() {
        List<SelectOption> res = new List<SelectOption>();
        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        for (String api : globalDescribe.keySet()) {
            Schema.DescribeSObjectResult d = globalDescribe.get(api).getDescribe();
            if (d.isQueryable() && !d.isCustomSetting()) {
                res.add(new SelectOption(d.getLabel(), api));
            }
        }
        res.sort(new ComparatorSelectOptionByLabel());
        return res;
    }
    
    
    private static List<SourceFieldOption> buildSourceFieldOptions(String sourceObjectName, String relationshipPath) {
        List<SourceFieldOption> options = new List<SourceFieldOption>();
        Schema.DescribeSObjectResult describeSObj;
        
        // 1. root
        if (String.isBlank(relationshipPath)) {
            describeSObj = describeSObjResult(sourceObjectName);
            options.addAll(describeFields(describeSObj, null));
            options.sort(new ComparatorSourceFieldOptionByLabel());
            return options;
        }
        
        List<RelationSegment> parsedSegments = parsePathWithType(relationshipPath);
        if (parsedSegments.isEmpty()) {
            describeSObj = describeSObjResult(sourceObjectName);
            options.addAll(describeFields(describeSObj, null));
            options.sort(new ComparatorSourceFieldOptionByLabel());
            return options;
        }
        
        RelationSegment lastSegment = parsedSegments.remove(parsedSegments.size()-1);
        Schema.DescribeSObjectResult current = describeSObjResult(sourceObjectName);
        for (RelationSegment seg : parsedSegments) {
            Schema.DescribeFieldResult relationField = findRelationField(current, seg.relationshipName);
            List<Schema.SObjectType> targets = relationField.getReferenceTo();
            if (seg.typeOverride != null) {
                for (Schema.SObjectType t : targets) {
                    String objectName = String.valueOf(t);
                    if (objectName == seg.typeOverride) {
                        current = describeSObjResult(objectName);
                        break;
                    }
                }
            } else {
                current = describeSObjResult(String.valueOf(targets[0]));
            }
        }
        
        List<Schema.SObjectType> lastSegmentTargets = findRelationField(current, lastSegment.relationshipName).getReferenceTo();
        if (lastSegmentTargets.size() == 1) {
            describeSObj = describeSObjResult(String.valueOf(lastSegmentTargets[0]));
            options.addAll(describeFields(describeSObj, null));
        } else {
            // polimorphic like Owner:User or Owner:Queue
            for (Schema.SObjectType t : lastSegmentTargets) {
                describeSObj = describeSObjResult(String.valueOf(t));
                String typeApi = describeSObj.getName(); // "User", "Queue"
                options.addAll(describeFields(describeSObj, typeApi));
            }
        }
        
        options.sort(new ComparatorSourceFieldOptionByLabel());
        return options;
    }
    
    private class RelationSegment {
        String relationshipName;
        String typeOverride;
    }
    
    private static List<RelationSegment> parsePathWithType(String path) {
        List<RelationSegment> res = new List<RelationSegment>();
        if (String.isBlank(path)) return res;
        String norm = path.endsWith('.') ? path.substring(0, path.length()-1) : path;
        
        for (String raw : norm.split('\\.')) {
            if (String.isBlank(raw)) {
                continue;
            }
            RelationSegment seg = new RelationSegment();
            
            if (raw.contains(':')) {
                List<String> parts = raw.split(':');
                seg.relationshipName = parts[0];
                seg.typeOverride = parts.size() > 1 ? parts[1] : null;
            } else {
                seg.relationshipName = raw;
            }
            res.add(seg);
        }
        return res;
    }
    
    private static List<SourceFieldOption> describeFields(Schema.DescribeSObjectResult describeSObj, String prefix) {
        List<SourceFieldOption> out = new List<SourceFieldOption>();
        if (describeSObj == null) {
            return out;
        }
        
        for (Schema.SObjectField f : describeSObj.fields.getMap().values()) {
            Schema.DescribeFieldResult fr = f.getDescribe();
            String val = String.isNotBlank(prefix) ? prefix + ':' + fr.getName() : fr.getName();
            String lbl = String.isNotBlank(prefix) ? prefix + ':' + fr.getLabel() : fr.getLabel();
            
            if (fr.getType() == Schema.DisplayType.REFERENCE) {
                // id field
                out.add(new SourceFieldOption(val, lbl, false, null));
                // relation
                if (String.isNotBlank(fr.getRelationshipName())) {
                    String relVal = String.isNotBlank(prefix) ? prefix + ':' + fr.getRelationshipName() : fr.getRelationshipName();
                    out.add(new SourceFieldOption(relVal, relVal, true, fr.getRelationshipName()));
                }
            } else {
                out.add(new SourceFieldOption(val, lbl, false, null));
            }
        }
        return out;
    }
    
    private static Schema.DescribeFieldResult findRelationField(Schema.DescribeSObjectResult onObj, String relationshipName) {
        for (Schema.SObjectField f : onObj.fields.getMap().values()) {
            Schema.DescribeFieldResult fr = f.getDescribe();
            if (fr.getType() == Schema.DisplayType.REFERENCE && relationshipName == fr.getRelationshipName()) {
                return fr;
            }
        }
        return null;
    }
    
    private static List<SelectOption> buildSelectOptionsWithRelationDuplicates(String rootSObject) {
        List<SelectOption> out = new List<SelectOption>();
        Schema.DescribeSObjectResult d = describeObjectByPath(rootSObject, null);

        for (Schema.SObjectField f : d.fields.getMap().values()) {
            Schema.DescribeFieldResult fr = f.getDescribe();

            if (fr.getType() == Schema.DisplayType.REFERENCE) {
                out.add(new SelectOption(fr.getLabel(), fr.getName()));
                if (String.isNotBlank(fr.getRelationshipName())) {
                    out.add(new SelectOption(fr.getRelationshipName(), fr.getRelationshipName()));
                }
            } else {
                out.add(new SelectOption(fr.getLabel(), fr.getName()));
            }
        }
        out.sort(new ComparatorSelectOptionByLabel());
        return out;
    }

    private static List<SelectOption> buildTargetFieldOptions(String targetObjectName) {
        List<SelectOption> out = new List<SelectOption>();

        for (Schema.SObjectField f : describeSObjResult(targetObjectName).fields.getMap().values()) {
            Schema.DescribeFieldResult fr = f.getDescribe();
            out.add(new SelectOption(fr.getLabel(), fr.getName()));
        }
        out.sort(new ComparatorSelectOptionByLabel());
        return out;
    }

    private static List<SelectOption> getLookupTransformationOptions(Id excludeId) {
        List<SelectOption> res = new List<SelectOption>();
        res.add(new SelectOption('none', ''));
        for (Object_Transformation__c ot : [
            SELECT Id, Name FROM Object_Transformation__c
            WHERE Id != :excludeId
            ORDER BY Name
        ]) {
            res.add(new SelectOption(ot.Name, String.valueOf(ot.Id)));
        }
        return res;
    }

    // =========================
    // DESCRIBE UTILS
    // =========================

    private static Schema.DescribeSObjectResult describeObjectByPath(String rootSObject, String relationshipName) {
        if (String.isBlank(rootSObject)) {
            return null;
        }
        Schema.DescribeSObjectResult current = describeSObjResult(rootSObject);;
        if (String.isBlank(relationshipName)) {
            return current;
        }
        
        for (Schema.SObjectField f : current.fields.getMap().values()) {
            Schema.DescribeFieldResult fr = f.getDescribe();
            if (fr.getType() == Schema.DisplayType.REFERENCE && fr.getRelationshipName() == relationshipName) {
                if (fr.getReferenceTo().isEmpty()) {
                    return null;
                }
                return describeSObjResult(String.valueOf(fr.getReferenceTo()[0]));
            }
        }
        return null;
    }

    private static Schema.DescribeFieldResult describeFieldByPath(String rootSObject, String fullPath) {
        if (String.isBlank(rootSObject) || String.isBlank(fullPath)) return null;
        Integer lastDot = fullPath.lastIndexOf('.');
        String relPath = (lastDot == -1) ? null : fullPath.substring(0, lastDot + 1);
        String lastToken = (lastDot == -1) ? fullPath : fullPath.substring(lastDot + 1);

        Schema.DescribeSObjectResult d = describeObjectByPath(rootSObject, relPath);
        if (d == null) return null;

        Schema.SObjectField fld = d.fields.getMap().get(lastToken);
        if (fld != null) return fld.getDescribe();
        return null;
    }

    // =========================
    // SORTERY
    // =========================

    public class ComparatorSelectOptionByLabel implements Comparator {
        public Integer compare(Object a, Object b) {
            SelectOption x = (SelectOption) a;
            SelectOption y = (SelectOption) b;
            return x.label.toLowerCase().compareTo(y.label.toLowerCase());
        }
    }

    public class ComparatorSourceFieldOptionByLabel implements System.Comparator {
        public Integer compare(Object a, Object b) {
            SourceFieldOption x = (SourceFieldOption) a;
            SourceFieldOption y = (SourceFieldOption) b;
            return x.label.compareTo(y.label);
        }
    }

    private static String chooseDefaultObject(List<SelectOption> opts, String preferred) {
        for (SelectOption o : opts) if (o.value == preferred) return preferred;
        return (opts.isEmpty() ? null : opts[0].value);
    }

    global class ObjectTransformationDTO {
        @AuraEnabled global Object_Transformation__c record;
        @AuraEnabled global List<SelectOption> sourceObjectOptions;
        @AuraEnabled global List<SelectOption> targetObjectOptions;
        @AuraEnabled global List<SelectOption> criteriaFieldOptions;
        @AuraEnabled global List<SelectOption> criteriaOperatorOptions;
        @AuraEnabled global SOQLHelper.FilterDefinition filterDefinition;
        @AuraEnabled global List<FieldTransformationData> fieldTransformations;
        @AuraEnabled global List<SelectOption> matchingByOptions;
    }
    
    global class FieldTransformationData {
        @AuraEnabled global Field_Transformation__c record;
        @AuraEnabled global List<SourceFieldOption> availableSourceFields;
        @AuraEnabled global List<SelectOption> availableTargetFields;
        @AuraEnabled global Boolean lookupTransformation;
        @AuraEnabled global Boolean fixedTargetValue;
    }
    
    
    global virtual class SelectOption {
        @AuraEnabled global String label;
        @AuraEnabled global String value;
        SelectOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }
    
    global class SourceFieldOption extends SelectOption {
        @AuraEnabled public Boolean isReference;
        @AuraEnabled public String relationshipName;
        
        public SourceFieldOption(String value, String label, Boolean isReference, String relationshipName) {
            super(value, label);
            this.isReference = isReference;
            this.relationshipName = relationshipName;
        }
    }
}
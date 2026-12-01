# Document ingestion, chunking and vector index management.
import json
import urllib.error
import urllib.parse
from common import E, ddb, s3, search, embed

# Create the passages index on first ingestion if absent.
def ensure_index():
    try:
        search('/passages')
    except urllib.error.HTTPError as e:
        if e.code != 404: raise
        try:
            search('/passages','PUT',{'settings':{'index.knn':True},'mappings':{'properties':{'vector':{'type':'knn_vector','dimension':1024,'method':{'name':'hnsw','engine':'faiss','space_type':'l2'}},'text':{'type':'text'},'source':{'type':'keyword'},'revision':{'type':'keyword'},'group':{'type':'keyword'},'section':{'type':'integer'},'version':{'type':'keyword'}}}})
        except urllib.error.HTTPError as err:
            if err.code != 400: raise
            search('/passages')

# ENTRY POINT 2: turn S3 document events into searchable passages.
def indexer(event, context):
    ensure_index()
    for record in event['Records']:
        for item in json.loads(record['body']).get('Records',[]):
            obj = item['s3']['object']
            key = urllib.parse.unquote_plus(obj['key'])
            # Accept supported text formats and recognized knowledge prefixes only.
            if not key.startswith(('jira/','approved/','restricted/')) or not key.endswith(('.txt','.md')): continue
            # Track the active authorized revision using one DynamoDB record per source.
            pk = 'DOC#'+key
            try:
                current = s3.get_object(Bucket=E['BUCKET'],Key=key)
            except s3.exceptions.NoSuchKey:
                ddb.put_item(Item={'pk':pk,'active':False})
                continue
            # Read the current S3 version and derive the group from the object prefix.
            revision = current['VersionId']
            group = 'engineering' if key.startswith('restricted/') else 'support'
            text = current['Body'].read(250001).decode('utf-8')
            if len(text)>250000: raise ValueError('Document too large')
            # Withdraw older revision until new index is searchable.
            ddb.put_item(Item={'pk':pk,'active':False})
            # Split text into 220-word windows with 40-word overlap to retain context.
            words = text.split()
            for i,start in enumerate(range(0,len(words),180)):
                chunk = ' '.join(words[start:start+220])
                # Store passage text, vector and metadata together in OpenSearch.
                search('/passages/_doc','POST',{'text':chunk,'vector':embed(chunk),'source':key,'revision':revision,'group':group,'section':i+1,'version':current.get('Metadata',{}).get('product-version','unspecified')})
            # Mark the revision active; search visibility can lag behind writes.
            ddb.put_item(Item={'pk':pk,'active':True,'revision':revision,'group':group})


# Read-only Jira synchronization into the S3 knowledge bucket.
import base64, re
from common import E, secret, http, s3

# ENTRY POINT 4: read resolved Jira issues and upload text to S3.
def jira(event, context):
    cfg = secret('JIRA_SECRET')
    # Restrict the configured URL to an Atlassian Cloud host before sending credentials.
    base = cfg['base_url'].rstrip('/')
    if not re.fullmatch(r'https://[a-zA-Z0-9-]+\.atlassian\.net',base): raise ValueError('Invalid Jira Cloud URL')
    project = E['JIRA_PROJECT']
    if not re.fullmatch(r'[A-Z][A-Z0-9_]+',project): raise ValueError('Invalid project key')
    # Authenticate with the configured Jira email and API token.
    auth = 'Basic '+base64.b64encode((cfg['email']+':'+cfg['api_token']).encode()).decode()
    token = None
    # Paginate through resolved issues returned by Jira.
    while True:
        payload = {'jql':f'project = {project} AND statusCategory = Done ORDER BY updated DESC','fields':['summary','description','resolution','updated'],'maxResults':25}
        if token: payload['nextPageToken']=token
        page = http(base+'/rest/api/3/search/jql','POST',payload,{'Authorization':auth})
        for issue in page.get('issues',[]):
            f=issue['fields']
            # Extract plain text from Atlassian Document Format.
            def flatten(x):
                if isinstance(x,dict): return (' '+x.get('text','') if x.get('type')=='text' else '')+' '.join(flatten(y) for y in x.get('content',[]))
                return str(x or '')
            content = f"{issue['key']}: {f['summary']}\n{flatten(f.get('description'))}\nResolution: {(f.get('resolution') or {}).get('name','')}\nUpdated: {f.get('updated')}\nSource: {base}/browse/{issue['key']}"
            # Write a source document; S3 notification starts the embedding workflow.
            s3.put_object(Bucket=E['BUCKET'],Key='jira/'+issue['key']+'.txt',Body=content.encode(),ContentType='text/plain')
        token=page.get('nextPageToken')
        if not token: break

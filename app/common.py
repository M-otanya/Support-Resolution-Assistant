# Shared AWS clients and helper functions imported by the four Lambda modules.
import os, json, hashlib, urllib.request
import boto3
from botocore.auth import SigV4Auth
from botocore.awsrequest import AWSRequest

# Terraform supplies resource names and secret ARNs through environment variables.
E = os.environ
REGION = E['AWS_REGION']
# Reuse AWS SDK clients across warm invocations; execution roles supply credentials.
ddb = boto3.resource('dynamodb').Table(E['TABLE'])
s3 = boto3.client('s3')
br = boto3.client('bedrock-runtime')
sm = boto3.client('secretsmanager')
sqs = boto3.client('sqs')

# Read current integration credentials at runtime.
def secret(name):
    return json.loads(sm.get_secret_value(SecretId=E[name])['SecretString'])

# Send JSON requests to external Slack and Jira HTTPS APIs.
def http(url, method='GET', payload=None, headers=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={'Content-Type':'application/json', **(headers or {})})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.loads(r.read())

# Sign OpenSearch Serverless data-plane requests using AWS Signature Version 4.
def search(path, method='GET', payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    url = E['SEARCH'] + path
    headers = {'Content-Type':'application/json','x-amz-content-sha256':hashlib.sha256(data or b'').hexdigest()}
    req = AWSRequest(method=method,url=url,data=data,headers=headers)
    # Use Lambda role credentials and the aoss signing service.
    SigV4Auth(boto3.Session().get_credentials(),'aoss',REGION).add_auth(req)
    with urllib.request.urlopen(urllib.request.Request(url,data=data,method=method,headers=dict(req.headers)),timeout=20) as r:
        return json.loads(r.read())

# Convert text into a normalized 1024-dimensional Titan V2 vector; use the same model for queries and documents.
def embed(text):
    return json.loads(br.invoke_model(modelId='amazon.titan-embed-text-v2:0',body=json.dumps({'inputText':text,'dimensions':1024,'normalize':True}))['body'].read())['embedding']

# Read the latest role or document revision with a strongly consistent DynamoDB read.
def state(pk):
    return ddb.get_item(Key={'pk':pk},ConsistentRead=True).get('Item',{})


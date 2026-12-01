# Slack request authentication and asynchronous question ingestion.
import base64, hashlib, hmac, json, time
import urllib.parse
from common import E, secret, sqs

# ENTRY POINT 1: authenticate Slack requests, enqueue work and acknowledge promptly.
def ingress(event, context):
    headers = {k.lower():v for k,v in event.get('headers',{}).items()}
    body = base64.b64decode(event['body']) if event.get('isBase64Encoded') else event.get('body','').encode()
    # Reject requests outside the five-minute replay window.
    stamp = headers.get('x-slack-request-timestamp','')
    try:
        if abs(time.time()-int(stamp)) > 300: raise ValueError()
    except ValueError:
        return {'statusCode':401,'body':'Invalid timestamp'}
    key = secret('SLACK_SECRET')['signing_secret']
    # Compute Slack HMAC signature over the original request bytes.
    expected = 'v0='+hmac.new(key.encode(),b'v0:'+stamp.encode()+b':'+body,hashlib.sha256).hexdigest()
    if key == 'REPLACE_ME' or not hmac.compare_digest(expected,headers.get('x-slack-signature','')):
        return {'statusCode':401,'body':'Invalid signature'}
    # Parse command form fields after signature verification.
    p = {k:v[0] for k,v in urllib.parse.parse_qs(body.decode()).items()}
    if p.get('team_id') != E['WORKSPACE'] or p.get('command') != '/ask-support':
        return {'statusCode':403,'body':'Forbidden'}
    if not p.get('text','').strip(): return {'statusCode':200,'body':'Usage: /ask-support your question'}
    # Queue the question so model inference does not delay acknowledgement.
    sqs.send_message(QueueUrl=E['ANSWER_QUEUE'],MessageBody=json.dumps({k:p[k] for k in ('team_id','user_id','channel_id','text')}))
    return {'statusCode':200,'headers':{'Content-Type':'application/json'},'body':json.dumps({'response_type':'ephemeral','text':'Searching approved support sources...'})}


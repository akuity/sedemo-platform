"""Run the backstop policy's filters, with real Custodian, over canned instances.

Usage: filter_test.py <policy.yaml>
Prints the list of matched instance ids. Makes no AWS call: it only filters
in-memory dictionaries and never runs the policy.
"""
import datetime as d
import sys

import yaml
from c7n.config import Config
from c7n.resources import load_resources

load_resources(('aws.ec2',))
from c7n.policy import PolicyCollection  # noqa: E402  (needs the resources loaded)

NOW = d.datetime.now(d.timezone.utc)


def instance(name, demo, hours, state='running'):
    tag = {'Key': 'demo', 'Value': demo} if demo else {'Key': 'Name', 'Value': 'default'}
    return {
        'InstanceId': name,
        'State': {'Name': state},
        'LaunchTime': NOW - d.timedelta(hours=hours),
        'Tags': [tag],
    }


with open(sys.argv[1]) as f:
    data = yaml.safe_load(f)
config = Config.empty(region='us-west-2', account_id='1')
policy = list(PolicyCollection.from_data(data, config))[0]
policy.validate()

instances = [
    instance('forgotten', 'deploy-anywhere-vm', 12.1),
    instance('extended', 'deploy-anywhere-vm', 11.9),
    instance('stopped', 'deploy-anywhere-vm', 20, 'stopped'),
    instance('eks-node', None, 200),
    instance('other', 'dav-ingress-check', 50),
]
print([i['InstanceId'] for i in policy.resource_manager.filter_resources(instances)])

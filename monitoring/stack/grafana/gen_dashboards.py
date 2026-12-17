#!/usr/bin/env python3
# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

"""Generate the Grafana dashboards (JSON) from code.

The monitoring host runs this on every sync (stack/sync.sh) into
/opt/monitoring/dashboards, which Grafana provisions. Preview locally with
`python3 monitoring/stack/grafana/gen_dashboards.py /tmp/dashboards`.
`--promql` prints every panel query as a rule file for promtool. Units: percent (0-100), percentunit (0-1), bytes, Bps,
reqps, ms, s. Template variables: cluster, service (workload), instance, team.
"""

import json
import os
import re
import sys

DS = {'type': 'prometheus', 'uid': 'prometheus'}


class Board:
    def __init__(self, uid, title, tags, variables=()):
        self.uid, self.title, self.tags = uid, title, tags
        self.variables = list(variables)
        self.panels, self.y, self.next_id = [], 0, 1

    def row(self, title):
        self.panels.append({'type': 'row', 'title': title, 'id': self._id(), 'collapsed': False,
                            'gridPos': {'h': 1, 'w': 24, 'x': 0, 'y': self.y}, 'panels': []})
        self.y += 1

    def add(self, panels, h=8):
        w = 24 // len(panels)
        for i, p in enumerate(panels):
            p['id'] = self._id()
            p['gridPos'] = {'h': h, 'w': w, 'x': i * w, 'y': self.y}
            self.panels.append(p)
        self.y += h

    def _id(self):
        self.next_id += 1
        return self.next_id - 1

    def json(self):
        return {
            'uid': self.uid, 'title': self.title, 'tags': ['zackpro1'] + self.tags,
            'timezone': 'browser', 'schemaVersion': 39, 'version': 1, 'editable': False,
            'refresh': '1m', 'time': {'from': 'now-6h', 'to': 'now'},
            'templating': {'list': self.variables},
            'annotations': {'list': [{
                'name': 'Alerts', 'datasource': DS, 'enable': True, 'iconColor': 'red',
                'expr': 'ALERTS{alertstate="firing", severity=~"critical|warning"}',
                'titleFormat': '{{alertname}}', 'textFormat': '{{instance}}{{service}}'}]},
            'links': [{'title': 'ZackPro1', 'type': 'dashboards', 'tags': ['zackpro1'], 'asDropdown': True}],
            'panels': self.panels,
        }


def var(name, query, label=None, multi=True, include_all=True):
    return {'name': name, 'label': label or name, 'type': 'query', 'datasource': DS,
            'query': {'query': query, 'refId': name}, 'definition': query, 'refresh': 2,
            'multi': multi, 'includeAll': include_all, 'sort': 1,
            'current': {'selected': True, 'text': 'All', 'value': '$__all'} if include_all else {}}


def ts(title, targets, unit, desc='', stack=False, max_=None):
    p = {'type': 'timeseries', 'title': title, 'description': desc, 'datasource': DS,
            'targets': [{'expr': e, 'legendFormat': l, 'refId': chr(65 + i), 'datasource': DS}
                        for i, (e, l) in enumerate(targets)],
            'fieldConfig': {'defaults': {'unit': unit, 'custom': {
                'fillOpacity': 10, 'showPoints': 'never',
                'stacking': {'mode': 'normal' if stack else 'none'}}}, 'overrides': []},
            'options': {'legend': {'displayMode': 'table', 'placement': 'bottom', 'calcs': ['mean', 'max']},
                        'tooltip': {'mode': 'multi', 'sort': 'desc'}}}
    if max_ is not None:
        p['fieldConfig']['defaults']['max'] = max_
        p['fieldConfig']['defaults']['min'] = 0
    return p


def stat(title, expr, unit='none', thresholds=((None, 'green'),), desc='', instant=True):
    return {'type': 'stat', 'title': title, 'description': desc, 'datasource': DS,
            'targets': [{'expr': expr, 'refId': 'A', 'instant': instant, 'datasource': DS}],
            'fieldConfig': {'defaults': {'unit': unit, 'thresholds': {'mode': 'absolute', 'steps': [
                {'value': v, 'color': c} for v, c in thresholds]}}, 'overrides': []},
            'options': {'colorMode': 'background', 'graphMode': 'none', 'reduceOptions': {'calcs': ['lastNotNull']}}}


def table(title, targets, unit='none', desc=''):
    return {'type': 'table', 'title': title, 'description': desc, 'datasource': DS,
            'targets': [{'expr': e, 'legendFormat': l, 'refId': chr(65 + i), 'instant': True,
                            'format': 'table', 'datasource': DS} for i, (e, l) in enumerate(targets)],
            'fieldConfig': {'defaults': {'unit': unit}, 'overrides': []},
            'transformations': [{'id': 'merge'}, {'id': 'organize', 'options': {
                'excludeByName': {'Time': True, '__name__': True, 'job': True, 'env': True}}}],
            'options': {'showHeader': True, 'sortBy': [{'displayName': 'Value #A', 'desc': True}]}}


def alerts_list(title, matcher=''):
    return {'type': 'alertlist', 'title': title,
            'options': {'alertInstanceLabelFilter': matcher, 'datasource': 'Alertmanager',
                        'groupMode': 'default', 'maxItems': 50, 'sortOrder': 3,
                        'stateFilter': {'firing': True, 'pending': True}, 'viewMode': 'list'}}


RED_AMBER = ((None, 'green'), (1, 'red'))
GOOD_BAD = ((None, 'red'), (1, 'green'))


def overview():
    b = Board('zp-overview', 'Global overview', ['overview'])
    b.row('Health right now')
    b.add([
        stat('Critical alerts', 'count(ALERTS{alertstate="firing", severity="critical"}) or vector(0)', thresholds=RED_AMBER),
        stat('Warning alerts', 'count(ALERTS{alertstate="firing", severity="warning"}) or vector(0)',
                thresholds=((None, 'green'), (1, 'orange'))),
        stat('EC2 up / total', 'sum(up{job="node"})', thresholds=GOOD_BAD,
                desc='Instances tagged Monitoring=node-exporter that answer on :9100.'),
        stat('ECS services running', 'count(service:ecs_cpu_utilization:percent) or vector(0)',
                desc='otel-demo runs 08:00-18:00 Asia/Jerusalem SUN-THU; 0 outside is expected.'),
        stat('ALB unhealthy targets', 'max(aws_applicationelb_un_healthy_host_count_maximum) or vector(0)', thresholds=RED_AMBER),
        stat('Scrape targets down', 'count(up == 0) or vector(0)', thresholds=RED_AMBER),
    ], h=4)
    b.add([alerts_list('Firing alerts')], h=8)
    b.row('otel-demo (ECS cluster)')
    b.add([
        ts('Requests per service', [('topk(10, service:red_requests:rate5m)', '{{service}}')], 'reqps'),
        ts('Error ratio per service', [('topk(10, service:red_error_ratio:rate5m)', '{{service}}')], 'percentunit'),
        ts('ALB requests and 5xx (per 5m)', [
            ('sum(aws_applicationelb_request_count_sum)', 'requests'),
            ('sum(aws_applicationelb_httpcode_target_5_xx_count_sum + aws_applicationelb_httpcode_elb_5_xx_count_sum)', '5xx')], 'short'),
    ])
    b.row('EC2 fleet')
    b.add([
        ts('CPU', [('instance:node_cpu_utilization:ratio', '{{instance}}')], 'percentunit', max_=1),
        ts('Memory', [('instance:node_memory_utilization:ratio', '{{instance}}')], 'percentunit', max_=1),
        ts('Lowest free disk', [('min by (instance) (instance:node_filesystem_avail:ratio)', '{{instance}}')], 'percentunit', max_=1),
    ])
    return b


def ecs_cluster():
    b = Board('zp-ecs-cluster', 'ECS cluster', ['ecs'], [
        var('cluster', 'label_values(aws_ecs_cpuutilization_average, dimension_ClusterName)', multi=False, include_all=False)])
    sel = 'dimension_ClusterName="$cluster"'
    b.row('Capacity: usage vs task size (Fargate: task size = request = limit)')
    b.add([
        stat('Services reporting', f'count(service:ecs_cpu_utilization:percent{{{sel}}}) or vector(0)'),
        stat('Avg CPU of task size', f'avg(service:ecs_cpu_utilization:percent{{{sel}}})', 'percent',
                ((None, 'green'), (70, 'orange'), (90, 'red'))),
        stat('Max memory of task size', f'max(service:ecs_memory_utilization_max:percent{{{sel}}})', 'percent',
                ((None, 'green'), (80, 'orange'), (90, 'red'))),
        stat('Task stops (last 1h, non-scheduler)',
                'sum(max_over_time(aws_monitoring_ecs_task_stopped_sum{dimension_StopCode!="ServiceSchedulerInitiated"}[1h])) or vector(0)',
                thresholds=((None, 'green'), (1, 'orange'), (3, 'red'))),
    ], h=4)
    b.add([
        ts('CPU % of task size per service', [(f'service:ecs_cpu_utilization:percent{{{sel}}}', '{{service}}')], 'percent'),
        ts('Peak memory % of task size per service', [(f'service:ecs_memory_utilization_max:percent{{{sel}}}', '{{service}}')], 'percent'),
    ], h=9)
    b.row('Workloads')
    b.add([
        table('Services: CPU and memory of task size', [
            (f'service:ecs_cpu_utilization:percent{{{sel}}}', 'cpu'),
            (f'service:ecs_memory_utilization_max:percent{{{sel}}}', 'mem')], 'percent'),
        table('Task stops by reason (last 24h)', [
            ('sum by (service, dimension_StopCode) (max_over_time(aws_monitoring_ecs_task_stopped_sum[24h]))', '')]),
    ], h=10)
    return b


def workload():
    b = Board('zp-workload', 'Workload', ['ecs', 'red'], [
        var('service', 'label_values(service:ecs_cpu_utilization:percent, service)', multi=False, include_all=False)])
    s = 'service="$service"'
    b.row('RED (from span metrics, server/consumer spans)')
    b.add([
        ts('Rate', [(f'service:red_requests:rate5m{{{s}}}', 'req/s')], 'reqps'),
        ts('Errors', [(f'service:red_error_ratio:rate5m{{{s}}}', '5m'), (f'service:red_error_ratio:rate1h{{{s}}}', '1h'),
                        ('vector(0.005)', 'SLO budget 0.5%')], 'percentunit'),
        ts('Duration', [(f'service:red_latency_ms:p50_5m{{{s}}}', 'p50'), (f'service:red_latency_ms:p95_5m{{{s}}}', 'p95'),
                        (f'service:red_latency_ms:p99_5m{{{s}}}', 'p99')], 'ms'),
    ])
    b.row('Resources vs limits (Fargate task size)')
    b.add([
        ts('CPU % of task', [(f'service:ecs_cpu_utilization:percent{{{s}}}', 'avg'), ('vector(90)', 'alert')], 'percent', max_=100),
        ts('Peak memory % of task', [(f'service:ecs_memory_utilization_max:percent{{{s}}}', 'max'), ('vector(90)', 'alert')], 'percent', max_=100),
        ts('Task stops / OOM kills (per 5m)', [
            (f'aws_monitoring_ecs_task_stopped_sum{{{s}}}', '{{dimension_StopCode}}'),
            (f'aws_monitoring_ecs_task_oom_killed_sum{{{s}}}', 'OOM')], 'short'),
    ])
    b.add([alerts_list('Alerts for this service', 'service=$service')], h=6)
    return b


def ec2_fleet():
    b = Board('zp-ec2-fleet', 'EC2 fleet', ['ec2'], [
        var('team', 'label_values(up{job="node"}, team)'),
        var('asg', 'label_values(up{job="node"}, asg)', label='ASG'),
        var('instance', 'label_values(up{job="node", team=~"$team"}, instance)')])
    s = 'instance=~"$instance", team=~"$team"'
    b.row('Fleet')
    b.add([
        table('Instances', [
            (f'up{{job="node", {s}}}', 'up'),
            (f'instance:node_cpu_utilization:ratio{{{s}}}', 'cpu'),
            (f'instance:node_memory_utilization:ratio{{{s}}}', 'mem'),
            (f'min by (instance) (instance:node_filesystem_avail:ratio{{{s}}})', 'disk free')], 'percentunit'),
        table('Top CPU consumers (1h avg)', [(f'topk(5, avg_over_time(instance:node_cpu_utilization:ratio{{{s}}}[1h]))', '')], 'percentunit'),
    ], h=7)
    b.row('Saturation')
    b.add([
        ts('CPU', [(f'instance:node_cpu_utilization:ratio{{{s}}}', '{{instance}}')], 'percentunit', max_=1),
        ts('Memory', [(f'instance:node_memory_utilization:ratio{{{s}}}', '{{instance}}')], 'percentunit', max_=1),
        ts('CPU credits (burstable)', [('aws_ec2_cpucredit_balance_minimum', '{{tag_Name}}')], 'short'),
    ])
    b.add([
        ts('Disk free', [(f'instance:node_filesystem_avail:ratio{{{s}}}', '{{instance}} {{mountpoint}}')], 'percentunit', max_=1),
        ts('Disk fill forecast (free bytes in 24h, 6h trend)', [
            (f'predict_linear(node_filesystem_avail_bytes{{job="node", {s}, fstype!~"tmpfs|overlay"}}[6h], 86400)',
                '{{instance}} {{mountpoint}}')], 'bytes', desc='Below 0 = the disk fills within a day.'),
        ts('Disk IO busy', [(f'instance:node_disk_io_time:ratio{{{s}}}', '{{instance}} {{device}}')], 'percentunit', max_=1),
    ])
    b.add([
        ts('Network', [(f'instance:node_network_bytes:rate5m{{{s}}}', '{{instance}}')], 'Bps'),
        ts('Disk throughput', [
            (f'sum by (instance) (rate(node_disk_read_bytes_total{{{s}}}[5m]))', '{{instance}} read'),
            (f'sum by (instance) (rate(node_disk_written_bytes_total{{{s}}}[5m]))', '{{instance}} write')], 'Bps'),
        ts('Load per CPU', [(f'node_load5{{{s}}} / on (instance) count by (instance) (node_cpu_seconds_total{{mode="idle", {s}}})',
                                '{{instance}}')], 'short'),
    ])
    return b


def cost():
    b = Board('zp-cost', 'Cost and efficiency', ['cost'])
    b.row('Right-sizing candidates (last 24h)')
    b.add([
        table('ECS services: avg CPU / peak memory % of task size (low = over-provisioned)', [
            ('sort(service:ecs_cpu_utilization:avg1d)', 'cpu avg'),
            ('service:ecs_memory_utilization_max:max1d', 'mem peak')], 'percent'),
        table('EC2: avg CPU / peak memory', [
            ('sort(instance:node_cpu_utilization:avg1d)', 'cpu avg'),
            ('instance:node_memory_utilization:max1d', 'mem peak')], 'percentunit'),
    ], h=10)
    b.row('Spend drivers')
    b.add([
        ts('NAT gateway bytes out (per 5m, $0.045/GB)', [('aws_natgateway_bytes_out_to_destination_sum', '{{dimension_NatGatewayId}}')], 'bytes'),
        ts('CloudWatch metrics requested by YACE (per cycle)', [('increase(yace_cloudwatch_getmetricdata_metrics_requested_total[5m])', 'metrics')],
            'short', desc='$0.01 per 1,000 metrics. ~66 per 5 min = about $6/month.'),
        ts('Low-utilization EC2 (CPU < 10% over 1h)', [('avg_over_time(instance:node_cpu_utilization:ratio[1h]) < 0.10', '{{instance}}')],
            'percentunit'),
    ])
    b.add([alerts_list('Open cost findings', 'severity=info')], h=6)
    return b


def health():
    b = Board('zp-monitoring-health', 'Monitoring health', ['meta'])
    b.row('Stack')
    b.add([
        stat('Targets up', 'sum(up)', thresholds=GOOD_BAD),
        stat('Targets down', 'count(up == 0) or vector(0)', thresholds=RED_AMBER),
        stat('Active series', 'prometheus_tsdb_head_series', thresholds=((None, 'green'), (40000, 'orange'), (50000, 'red'))),
        stat('TSDB size', 'prometheus_tsdb_storage_blocks_bytes + prometheus_tsdb_wal_storage_size_bytes', 'bytes'),
        stat('Rule eval failures (1h)', 'sum(increase(prometheus_rule_evaluation_failures_total[1h]))', thresholds=RED_AMBER),
        stat('Notification failures (1h)', 'sum(increase(alertmanager_notifications_failed_total[1h]))', thresholds=RED_AMBER),
    ], h=4)
    b.add([
        table('Scrape targets', [('up', 'up'), ('scrape_duration_seconds', 'duration'), ('scrape_samples_post_metric_relabeling', 'samples')]),
        ts('Series per job', [('sum by (job) (scrape_samples_post_metric_relabeling)', '{{job}}')], 'short'),
    ], h=8)
    b.row('Pipelines')
    b.add([
        ts('Alertmanager notifications', [
            ('sum by (integration) (rate(alertmanager_notifications_total[5m]))', '{{integration}} sent'),
            ('sum by (integration) (rate(alertmanager_notifications_failed_total[5m]))', '{{integration}} failed')], 'short'),
        ts('Rule group duration vs interval', [('prometheus_rule_group_last_duration_seconds', '{{rule_group}}')], 's'),
        ts('otel-collector export failures', [
            ('sum by (exporter) (rate(otelcol_exporter_send_failed_spans[5m]) or rate(otelcol_exporter_send_failed_metric_points[5m]) or rate(otelcol_exporter_send_failed_log_records[5m]))',
                '{{exporter}}')], 'short'),
    ])
    b.add([
        ts('Prometheus memory', [('process_resident_memory_bytes{job=~"prometheus|alertmanager|grafana"}', '{{job}}')], 'bytes'),
        ts('YACE CloudWatch API calls', [('sum by (action) (rate(yace_cloudwatch_requests_total[15m]))', '{{action}}')], 'short'),
    ])
    return b


BUILDERS = (overview, ecs_cluster, workload, ec2_fleet, cost, health)


def render(board):
    return json.dumps(board.json(), indent=2, sort_keys=True) + '\n'


def promql_rules():
    """All panel queries as a recording-rule file, so promtool can parse them."""
    lines = ['groups:']
    for build in BUILDERS:
        board = build()
        lines.append('  - name: ' + board.uid)
        lines.append('    rules:')
        for i, panel in enumerate(board.json()['panels']):
            for j, target in enumerate(panel.get('targets', [])):
                expr = re.sub(r'\$\{?(team|service|instance|cluster)\}?', '.+', target['expr'])
                lines.append('      - record: dashboard:%s:%d_%d' % (board.uid.replace('-', '_'), i, j))
                lines.append('        expr: ' + json.dumps(expr))
    return '\n'.join(lines) + '\n'


def main():
    if '--promql' in sys.argv:
        sys.stdout.write(promql_rules())
        return
    if len(sys.argv) != 2:
        sys.exit('usage: gen_dashboards.py <output-dir> | --promql')
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for build in BUILDERS:
        board = build()
        with open(os.path.join(out, board.uid + '.json'), 'w') as f:
            f.write(render(board))
        print('wrote', board.uid)


if __name__ == '__main__':
    main()

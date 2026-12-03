#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

# ELK Auto Installer v2.10.32
# Target: Ubuntu 22.04 / 24.04, Elastic Stack 9.x
# Usage: sudo bash install-elk.sh ./elk.env

ENV_FILE="${1:-./elk.env}"
RUN_MODE="${2:-install}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ $EUID -ne 0 ]]; then
  echo "[ERROR] root 권한이 필요합니다. sudo로 실행하세요." >&2
  exit 1
fi
if [[ ! -f "$ENV_FILE" ]]; then
  echo "[ERROR] 환경파일을 찾을 수 없습니다: $ENV_FILE" >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

# ----------------------------- 이전 버전 호환 -----------------------------
# 이름이 바뀐 환경변수(GUIDE_* -> PROXYSG_*)와 프로필 값(proxysg_guide -> proxysg)을 이어받는다.
# 새 이름이 이미 지정되어 있으면 그 값을 우선한다. (예전 설치 파일/elk.env를 그대로 써도 설정이 사라지지 않게 하기 위한 처리)
while IFS= read -r _old_name; do
  case "$_old_name" in
    GUIDE_PROXY_FLOW_ENABLED) _new_name="PROXYSG_FLOW_ENABLED" ;;
    GUIDE_PROXY_CSV_FILTER_ENABLED) _new_name="PROXYSG_CSV_FILTER_ENABLED" ;;
    *) _new_name="PROXYSG_${_old_name#GUIDE_}" ;;
  esac
  if [[ -z "${!_new_name+x}" ]]; then printf -v "$_new_name" '%s' "${!_old_name}"; fi
done < <(compgen -A variable GUIDE_ || true)
[[ "${PROXYSG_PROCESS_SCRIPT:-}" == "/usr/local/sbin/elk-guide-log-process" ]] && PROXYSG_PROCESS_SCRIPT="/usr/local/sbin/elk-proxysg-log-process"
[[ "${PROXYSG_PROCESS_LOG:-}" == "/var/log/elk-guide-log-process.log" ]] && PROXYSG_PROCESS_LOG="/var/log/elk-proxysg-log-process.log"
[[ "${LOGSTASH_PROFILE:-}" == "proxysg_guide" ]] && LOGSTASH_PROFILE="proxysg"
unset _old_name _new_name

# ----------------------------- defaults -----------------------------
: "${INSTALL_ELASTICSEARCH:=true}"
: "${INSTALL_KIBANA:=true}"
: "${INSTALL_LOGSTASH:=true}"
: "${ELASTIC_MAJOR:=9.x}"
: "${ELASTIC_VERSION:=}"
: "${APT_REPOSITORY_URL:=https://artifacts.elastic.co/packages}"
: "${APT_GPG_KEY_URL:=https://artifacts.elastic.co/GPG-KEY-elasticsearch}"
: "${APT_PROXY:=}"
: "${HTTP_PROXY:=}"
: "${HTTPS_PROXY:=}"
: "${NO_PROXY:=127.0.0.1,localhost}"

: "${SET_HOSTNAME:=false}"
: "${SYSTEM_HOSTNAME:=elk01}"
: "${TIMEZONE:=Asia/Seoul}"
: "${ENABLE_NTP:=true}"
: "${DISABLE_SWAP:=true}"
: "${SWAP_CREATE_IF_NONE:=true}"      # DISABLE_SWAP=false 이고 swap 이 하나도 없을 때 swap 파일을 만든다 (안전망, swappiness 1)
: "${SWAP_SIZE_GB:=0}"                # 0 = 메모리의 절반 (최소 2GB, 최대 8GB)
: "${SWAP_FILE:=/swapfile}"
: "${VM_MAX_MAP_COUNT:=1048576}"
: "${SYSTEM_SWAPPINESS:=1}"
: "${OS_EXTEND_ROOT_LVM:=true}"
: "${INSTALL_LOG:=/var/log/elk-auto-install.log}"
: "${STATE_DIR:=/root/.elk-auto-installer}"
: "${SECRETS_FILE:=${STATE_DIR}/secrets.env}"
: "${BACKUP_DIR:=${STATE_DIR}/backups}"

# 설치 화면 진행률 표시
: "${INSTALL_PROGRESS_ENABLED:=true}"
: "${INSTALL_PROGRESS_BAR_WIDTH:=30}"
: "${APT_PROGRESS_ENABLED:=true}"
: "${APT_RETRIES:=10}"
: "${APT_CONNECT_TIMEOUT:=30}"
: "${APT_LOCK_TIMEOUT:=600}"            # seconds to wait for unattended-upgrades
: "${APT_404_REFRESH_RETRIES:=2}"       # refresh stale package lists after 404

: "${ES_CLUSTER_NAME:=elk-cluster}"
: "${ES_NODE_NAME:=elk01}"
: "${ES_NETWORK_HOST:=0.0.0.0}"
: "${ES_HTTP_PORT:=9200}"
: "${ES_TRANSPORT_PORT:=9300}"
: "${ES_ACTION_DESTRUCTIVE_REQUIRES_NAME:=true}"
: "${ES_PATH_DATA:=/var/lib/elasticsearch}"
: "${ES_PATH_LOGS:=/var/log/elasticsearch}"
: "${ELK_DATA_MOUNT:=}"                # e.g. /ELKDATA: mount must exist before modifying any data path
: "${ELK_NETWORK_DRIVE_ENABLED:=false}"
: "${ELK_NETWORK_DRIVE_SIZE_TB:=}"   # informational size, actual size comes from df/findmnt
: "${ELK_ALLOW_ES_ON_NFS:=false}"      # opt-in only; test Elasticsearch remote filesystem semantics first
: "${ES_DISCOVERY_MODE:=single-node}"
: "${ES_DISCOVERY_SEED_HOSTS:=}"
: "${ES_CLUSTER_INITIAL_MASTER_NODES:=}"
: "${ES_SECURITY_ENABLED:=true}"
: "${ES_ENROLLMENT_ENABLED:=true}"
: "${ES_HTTP_TLS_ENABLED:=true}"
: "${ES_TRANSPORT_TLS_ENABLED:=true}"
: "${ELASTIC_USERNAME:=elastic}"
: "${ELASTIC_PASSWORD:=}"
: "${ES_HEAP_MODE:=auto}"
: "${ES_HEAP_MIN:=16g}"
: "${ES_HEAP_MAX:=16g}"
: "${ES_BOOTSTRAP_MEMORY_LOCK:=false}"
: "${ES_LIMIT_NOFILE:=65535}"
: "${ES_LIMIT_NPROC:=4096}"
: "${ES_EXTRA_CONFIG_FILE:=}"
: "${ES_DISK_WATERMARK_LOW:=85%}"
: "${ES_DISK_WATERMARK_HIGH:=90%}"
: "${ES_DISK_WATERMARK_FLOOD_STAGE:=95%}"
: "${ES_CLUSTER_INFO_UPDATE_INTERVAL:=30s}"

: "${KIBANA_SERVER_NAME:=elk-kibana}"
: "${KIBANA_SERVER_HOST:=0.0.0.0}"
: "${KIBANA_SERVER_PORT:=5601}"
: "${KIBANA_PUBLIC_BASE_URL:=}"
: "${KIBANA_ES_HOST:=}"
: "${KIBANA_ES_SSL_VERIFICATION_MODE:=full}"
: "${KIBANA_SERVICE_TOKEN_NAME:=elk-auto-kibana}"
: "${KIBANA_SECURITY_ENCRYPTION_KEY:=}"
: "${KIBANA_REPORTING_ENCRYPTION_KEY:=}"
: "${KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY:=}"
: "${KIBANA_LOG_LEVEL:=info}"
: "${KIBANA_CREATE_DATA_VIEW:=true}"
: "${KIBANA_DATA_VIEW_NAME:=ELK Logs}"
: "${KIBANA_DATA_VIEW_TIME_FIELD:=@timestamp}"
: "${KIBANA_DATA_VIEW_ALLOW_NO_INDEX:=true}"
: "${KIBANA_CREATE_PROXYSG_DASHBOARD:=true}"
: "${KIBANA_PROXYSG_DASHBOARD_TITLE:=ProxySG Traffic & Security Overview}"
: "${KIBANA_PROXYSG_DASHBOARD_WIDGETS:=requests_total,traffic_total,response_avg,error_requests,requests_timeline,user_agent_top,server_ip_top,status_top,client_ip_top,username_top,host_top,category_top,filter_result_top,action_top,method_top,application_top,threat_risk_top,threat_id_top,ssl_cert_errors,ssl_cipher_strength}"
: "${KIBANA_CREATE_INITIAL_USER:=false}"
: "${KIBANA_INITIAL_USER_NAME:=}"
: "${KIBANA_INITIAL_USER_PASSWORD:=}"
: "${KIBANA_INITIAL_USER_ROLES:=viewer}"
: "${KIBANA_EXTRA_CONFIG_FILE:=}"
# v2.9.4: Kibana 로그인 사용 여부(false면 읽기 전용 익명 접속) / 세션 유휴 만료(비우면 Kibana 기본값)
: "${KIBANA_LOGIN_ENABLED:=true}"
: "${KIBANA_SESSION_IDLE_TIMEOUT:=}"

: "${INSTALL_NGINX:=false}"
: "${NGINX_SERVER_NAME:=_}"
: "${NGINX_HTTP_PORT:=80}"
: "${NGINX_HTTPS_PORT:=443}"
: "${NGINX_REDIRECT_HTTP_TO_HTTPS:=true}"
: "${NGINX_DISABLE_DEFAULT_SITE:=true}"
: "${NGINX_PROXY_HOST:=127.0.0.1}"
: "${NGINX_PROXY_PORT:=}"
: "${NGINX_CLIENT_MAX_BODY_SIZE:=100m}"
: "${NGINX_TLS_MODE:=selfsigned}"
: "${NGINX_TLS_CERT_FILE:=/etc/ssl/certs/kibana-selfsigned.crt}"
: "${NGINX_TLS_KEY_FILE:=/etc/ssl/private/kibana-selfsigned.key}"
: "${NGINX_TLS_CN:=}"
: "${NGINX_TLS_DAYS:=7300}"
: "${ES_CA_DAYS:=7300}"                 # Elasticsearch CA 인증서 유효기간(일) — 7300일 = 20년
: "${ES_CERT_DAYS:=7300}"               # Elasticsearch 서버(HTTP·transport) 인증서 유효기간(일) — CA 보다 길 수 없음
: "${ES_TLS_REISSUE:=true}"             # 처음 시작할 때 자동 생성된 인증서(약 2~3년)를 위 기간으로 다시 발급
: "${ES_CERT_EXTRA_SANS:=}"             # 서버 인증서에 더 넣을 이름/IP (쉼표)
: "${NGINX_TLS_PROTOCOLS:=TLSv1.2 TLSv1.3}"
: "${NGINX_TLS_CIPHERS:=HIGH:!aNULL:!MD5}"

: "${LOGSTASH_NODE_NAME:=elk-logstash}"
: "${LOGSTASH_PATH_DATA:=/var/lib/logstash}"
: "${LOGSTASH_PATH_LOGS:=/var/log/logstash}"
: "${LOGSTASH_PIPELINE_ID:=main}"
: "${LOGSTASH_PIPELINE_FILE:=/etc/logstash/conf.d/10-main.conf}"
: "${LOGSTASH_PROFILE:=generic}"
: "${LOGSTASH_HEAP_MIN:=2g}"
: "${LOGSTASH_HEAP_MAX:=2g}"
: "${LOGSTASH_PIPELINE_WORKERS:=0}"
: "${LOGSTASH_PIPELINE_BATCH_SIZE:=125}"
: "${LOGSTASH_PIPELINE_BATCH_DELAY:=50}"
: "${LOGSTASH_CONFIG_RELOAD_AUTOMATIC:=true}"
: "${LOGSTASH_CONFIG_RELOAD_INTERVAL:=3s}"
: "${LOGSTASH_QUEUE_TYPE:=persisted}"
: "${LOGSTASH_QUEUE_MAX_BYTES:=4gb}"
: "${LOGSTASH_QUEUE_PAGE_CAPACITY:=64mb}"
: "${LOGSTASH_QUEUE_DRAIN:=false}"
: "${LOGSTASH_DEAD_LETTER_QUEUE:=true}"
: "${LOGSTASH_DLQ_MAX_BYTES:=1gb}"
: "${LOGSTASH_API_ENABLED:=true}"
: "${LOGSTASH_API_HOST:=127.0.0.1}"
: "${LOGSTASH_API_PORT:=9600}"
: "${LOGSTASH_ES_USERNAME:=logstash_internal}"
: "${LOGSTASH_ES_PASSWORD:=}"
: "${LOGSTASH_ES_ROLE:=logstash_writer}"
: "${LOGSTASH_ES_HOST:=}"
: "${LOGSTASH_EXTRA_CONFIG_FILE:=}"

: "${LS_TCP_ENABLED:=true}"
: "${LS_TCP_HOST:=0.0.0.0}"
: "${LS_TCP_PORT:=5514}"
: "${LS_TCP_CODEC:=plain}"
: "${LS_UDP_ENABLED:=false}"
: "${LS_UDP_HOST:=0.0.0.0}"
: "${LS_UDP_PORT:=5514}"
: "${LS_UDP_CODEC:=plain}"
: "${LS_SYSLOG_ENABLED:=false}"
: "${LS_SYSLOG_HOST:=0.0.0.0}"
: "${LS_SYSLOG_PORT:=5515}"
: "${LS_BEATS_ENABLED:=false}"
: "${LS_BEATS_HOST:=0.0.0.0}"
: "${LS_BEATS_PORT:=5044}"
: "${LS_HTTP_ENABLED:=false}"
: "${LS_HTTP_HOST:=0.0.0.0}"
: "${LS_HTTP_PORT:=8080}"
: "${LS_HTTP_CODEC:=json}"
: "${LS_FILE_ENABLED:=false}"
: "${LS_FILE_PATHS:=/data/logs/*.log}"
: "${LS_FILE_EXCLUDE:=*.gz,*.zip,*.xz,*.zst}"
: "${LS_FILE_MODE:=tail}"
: "${LS_FILE_START_POSITION:=beginning}"
: "${LS_FILE_SINCEDB_PATH:=/var/lib/logstash/.sincedb-main}"
: "${LS_FILE_CODEC:=plain}"
: "${LS_FILE_IGNORE_OLDER:=}"
: "${LS_FILE_CLOSE_OLDER:=5m}"
: "${LS_FILE_COMPLETED_ACTION:=log}"
: "${LS_FILE_COMPLETED_LOG_PATH:=/var/log/logstash/completed-files.log}"

: "${INSTALL_FTP_SERVER:=true}"
: "${FTP_PACKAGE:=vsftpd}"
: "${FTP_LISTEN_ADDRESS:=0.0.0.0}"
: "${FTP_LISTEN_PORT:=21}"
: "${FTP_USER:=elkftp}"
: "${FTP_PASSWORD:=}"
: "${FTP_GROUP:=logstash}"
: "${FTP_USER_SHELL:=/usr/sbin/nologin}"
: "${FTP_ROOT_DIR:=/log}"
: "${FTP_UPLOAD_DIR:=/log/incoming}"
: "${FTP_ROOT_MODE:=0755}"
: "${FTP_UPLOAD_MODE:=2770}"
: "${FTP_LOCAL_UMASK:=0007}"
: "${FTP_CHROOT_LOCAL_USER:=true}"
: "${FTP_ALLOW_WRITEABLE_CHROOT:=false}"
: "${FTP_ALLOW_ANONYMOUS:=false}"
: "${FTP_DOWNLOAD_ENABLE:=false}"
: "${FTP_BANNER:=ELK Log Upload FTP}"
: "${FTP_ACTIVE_ENABLE:=false}"
: "${FTP_CONNECT_FROM_PORT_20:=false}"
: "${FTP_PASV_ENABLE:=true}"
: "${FTP_PASV_MIN_PORT:=40000}"
: "${FTP_PASV_MAX_PORT:=40100}"
: "${FTP_PASV_ADDRESS:=}"
: "${FTP_MAX_CLIENTS:=20}"
: "${FTP_MAX_PER_IP:=5}"
: "${FTP_IDLE_SESSION_TIMEOUT:=600}"
: "${FTP_DATA_CONNECTION_TIMEOUT:=120}"
: "${FTP_LOG_FILE:=/var/log/vsftpd.log}"
: "${FTP_TLS_ENABLED:=false}"
: "${FTP_TLS_FORCE:=true}"
: "${FTP_TLS_CERT_FILE:=/etc/ssl/certs/elk-vsftpd.crt}"
: "${FTP_TLS_KEY_FILE:=/etc/ssl/private/elk-vsftpd.key}"
: "${FTP_TLS_CN:=}"
: "${FTP_TLS_DAYS:=3650}"
: "${FTP_TLS_REQUIRE_REUSE:=false}"
: "${FTP_INTEGRATE_FILE_INGEST:=true}"

: "${PROXYSG_FLOW_ENABLED:=false}"
: "${PROXYSG_CLOUD_ENABLED:=false}"
: "${PROXYSG_CLOUD_API_ENABLED:=false}"
: "${PROXYSG_CLOUD_API_USERNAME:=}"
: "${PROXYSG_CLOUD_API_PASSWORD:=}"
: "${PROXYSG_CLOUD_API_URL:=https://portal.threatpulse.com:443/reportpod/logs/sync}"
: "${PROXYSG_CLOUD_API_LOOKBACK_DAYS:=1}"
: "${PROXYSG_CLOUD_API_INSECURE:=false}"
# Cloud 로그를 사용하지 않으면 API 수집도 반드시 비활성화합니다.
# elk.env에 과거 Cloud API 사용=true 값이 남아 있어도 미사용 선택을 우선합니다.
if [[ "${PROXYSG_CLOUD_ENABLED,,}" != "true" && "${PROXYSG_CLOUD_ENABLED,,}" != "yes" && "${PROXYSG_CLOUD_ENABLED}" != "1" ]]; then
  PROXYSG_CLOUD_API_ENABLED=false
  PROXYSG_CLOUD_API_INSECURE=false
fi
: "${PROXYSG_MAIN_SOURCE_DIR:=/home/main}"
: "${PROXYSG_SSL_SOURCE_DIR:=/home/ssl}"
: "${PROXYSG_CLOUD_SOURCE_DIR:=/home/cloud}"
: "${PROXYSG_MAIN_BACKUP_DIR:=/home/main_backup}"
: "${PROXYSG_SSL_BACKUP_DIR:=/home/ssl_backup}"
: "${PROXYSG_CLOUD_BACKUP_DIR:=/home/cloud_backup}"
: "${PROXYSG_MAIN_PROCESS_DIR:=/home/main_process}"
: "${PROXYSG_SSL_PROCESS_DIR:=/home/ssl_process}"
: "${PROXYSG_CLOUD_PROCESS_DIR:=/home/cloud_process}"
: "${PROXYSG_FILE_GLOB:=*.log.gz}"
: "${PROXYSG_DIR_MODE:=0775}"
: "${PROXYSG_PROCESS_SCRIPT:=/usr/local/sbin/elk-proxysg-log-process}"
: "${PROXYSG_PROCESS_LOG:=/var/log/elk-proxysg-log-process.log}"
: "${PROXYSG_PROCESS_CRON:=0 3 * * *}"
: "${PROXYSG_MAIN_SINCEDB:=/var/lib/logstash/sincedb-main}"
: "${PROXYSG_SSL_SINCEDB:=/var/lib/logstash/sincedb-ssl}"
: "${PROXYSG_CLOUD_SINCEDB:=/var/lib/logstash/sincedb-cloud}"
: "${PROXYSG_LOGSTASH_DISCOVER_INTERVAL:=5}"
: "${PROXYSG_LOGSTASH_MAX_OPEN_FILES:=1000}"
: "${PROXYSG_CSV_FILTER_ENABLED:=true}"
: "${PROXYSG_MAIN_LOG_FORMAT:=date time time-taken c-ip cs-username cs-auth-group s-supplier-name s-supplier-ip s-supplier-country s-supplier-failures x-exception-id sc-filter-result cs-categories cs(Referer)  sc-status s-action cs-method rs(Content-Type) cs-uri-scheme cs-host cs-uri-port cs-uri-path cs-uri-query cs-uri-extension cs(User-Agent) s-ip sc-bytes cs-bytes x-virus-id cs-threat-source cs-threat-id rs-threat-source rs-threat-id x-bluecoat-application-name x-bluecoat-application-operation x-bluecoat-application-groups cs-threat-risk x-bluecoat-access-security-policy-action x-bluecoat-access-security-policy-reason x-bluecoat-transaction-uuid x-icap-reqmod-header(X-ICAP-Metadata) x-icap-respmod-header(X-ICAP-Metadata)}"
: "${PROXYSG_SSL_LOG_FORMAT:=date time time-taken c-ip cs-username cs-auth-group s-supplier-name s-supplier-ip s-supplier-country s-supplier-failures x-exception-id sc-filter-result cs-categories sc-status s-action cs-method rs(Content-Type) cs-uri-scheme cs-host cs-uri-port cs-uri-extension cs(User-Agent) s-ip sc-bytes cs-bytes x-virus-id cs-threat-source cs-threat-id rs-threat-source rs-threat-id x-rs-certificate-observed-errors x-cs-ocsp-error x-rs-ocsp-error x-rs-connection-negotiated-cipher-strength x-rs-certificate-hostname x-rs-certificate-hostname-category cs-threat-risk x-rs-certificate-hostname-threat-risk x-bluecoat-access-security-policy-action x-bluecoat-access-security-policy-reason}"
: "${PROXYSG_CLOUD_LOG_FORMAT:=x-bluecoat-request-tenant-id date time x-bluecoat-appliance-name time-taken c-ip cs-userdn cs-auth-groups x-exception-id sc-filter-result cs-categories cs(Referer) sc-status s-action cs-method rs(Content-Type) cs-uri-scheme cs-host cs-uri-port cs-uri-path cs-uri-query cs-uri-extension cs(User-Agent) s-ip sc-bytes cs-bytes x-icap-reqmod-header(X-ICAP-Metadata) x-icap-respmod-header(X-ICAP-Metadata) x-data-leak-detected x-virus-id x-bluecoat-location-id x-bluecoat-location-name x-bluecoat-access-type x-bluecoat-application-name x-bluecoat-application-operation r-ip r-supplier-country x-rs-certificate-validate-status x-rs-certificate-observed-errors x-cs-ocsp-error x-rs-ocsp-error x-rs-connection-negotiated-ssl-version x-rs-connection-negotiated-cipher x-rs-connection-negotiated-cipher-size x-rs-certificate-hostname x-rs-certificate-hostname-categories x-cs-connection-negotiated-ssl-version x-cs-connection-negotiated-cipher x-cs-connection-negotiated-cipher-size x-cs-certificate-subject cs-icap-status cs-icap-error-details rs-icap-status rs-icap-error-details s-supplier-ip s-supplier-country s-supplier-failures x-cs-client-ip-country cs-threat-risk x-rs-certificate-hostname-threat-risk x-client-agent-type x-client-os x-client-agent-sw x-client-device-id x-client-device-name x-client-device-type x-client-security-posture-details x-client-security-posture-risk-score x-bluecoat-reference-id x-sc-connection-issuer-keyring x-sc-connection-issuer-keyring-alias x-cloud-rs x-bluecoat-placeholder cs(X-Requested-With) x-random-ipv6 x-bluecoat-transaction-uuid}"
: "${PROXYSG_MAIN_INDEX_PREFIX:=proxy-main}"
: "${PROXYSG_SSL_INDEX_PREFIX:=proxy-ssl}"
: "${PROXYSG_CLOUD_INDEX_PREFIX:=proxy-cloud}"
: "${PROXYSG_MAIN_DATA_VIEW_NAME:=main}"
: "${PROXYSG_SSL_DATA_VIEW_NAME:=ssl}"
: "${PROXYSG_CLOUD_DATA_VIEW_NAME:=cloud}"
: "${PROXYSG_ILM_POLICY_NAME:=proxy-retention-policy}"
: "${PROXYSG_INDEX_TEMPLATE_NAME:=proxy-index-template}"

: "${FILE_INGEST_MANAGER_ENABLED:=true}"
: "${FILE_INGEST_SOURCE_DIRS:=/log/incoming}"
: "${FILE_INGEST_STAGING_DIR:=/var/lib/elk-file-ingest/staging}"
: "${FILE_INGEST_STATE_DIR:=/var/lib/elk-file-ingest/state}"
: "${FILE_INGEST_BACKUP_DIR:=/backup/logs}"
: "${FILE_INGEST_DUPLICATE_DIR:=/backup/logs/duplicates}"
: "${FILE_INGEST_QUARANTINE_DIR:=/backup/logs/quarantine}"
: "${FILE_INGEST_COMPLETED_LOG:=/var/log/logstash/completed-files.log}"
: "${FILE_INGEST_EXTENSIONS:=log,txt,json,csv,gz,xz,zst,bz2}"
: "${FILE_INGEST_RECURSIVE:=true}"
: "${FILE_INGEST_MIN_AGE_SECONDS:=60}"
: "${FILE_INGEST_MAX_FILES_PER_RUN:=20}"
: "${FILE_INGEST_MAX_SOURCE_FILE_BYTES:=0}"
: "${FILE_INGEST_MIN_STAGING_FREE_GB:=20}"
: "${FILE_INGEST_DEDUPE_MODE:=content_sha256}"
: "${FILE_INGEST_DUPLICATE_ACTION:=archive}"
: "${FILE_INGEST_PLAIN_BACKUP_COMPRESSION:=zstd}"
: "${FILE_INGEST_COMPRESSION_LEVEL:=3}"
: "${FILE_INGEST_PRESERVE_RELATIVE_PATH:=true}"
: "${FILE_INGEST_DELETE_STAGING_AFTER_COMPLETE:=true}"
: "${FILE_INGEST_BACKUP_RETENTION_DAYS:=0}"
: "${FILE_INGEST_DUPLICATE_RETENTION_DAYS:=0}"
: "${FILE_INGEST_QUARANTINE_RETENTION_DAYS:=0}"
: "${FILE_INGEST_SCAN_INTERVAL:=1min}"
: "${FILE_INGEST_TIMER_RANDOM_DELAY:=10s}"
: "${FILE_INGEST_SOURCE_OWNER:=root}"
: "${FILE_INGEST_SOURCE_GROUP:=logstash}"
: "${FILE_INGEST_SOURCE_MODE:=0775}"
: "${FILE_INGEST_LOG:=/var/log/elk-file-ingest.log}"
: "${FILE_INGEST_LOCK_FILE:=/run/lock/elk-file-ingest.lock}"

: "${HEALTH_MONITOR_ENABLED:=true}"
: "${HEALTH_MONITOR_INTERVAL:=5min}"
: "${HEALTH_MONITOR_RANDOM_DELAY:=20s}"
: "${HEALTH_MONITOR_LOG:=/var/log/elk-health-monitor.log}"
: "${HEALTH_DISK_WARN_PERCENT:=85}"
: "${HEALTH_DISK_CRIT_PERCENT:=92}"
: "${HEALTH_AUTO_PAUSE_FILE_INGEST_ON_CRITICAL:=false}"

# 정기점검 HTML / Web Viewer (v2.9.38)
: "${ELK_REPORT_HTML_DIR:=/var/lib/elk-report}"
: "${ELK_REPORT_HTML_FILE:=${ELK_REPORT_HTML_DIR}/report.html}"
: "${ELK_REPORT_WEB_ENABLED:=true}"
: "${ELK_REPORT_WEB_HOST:=0.0.0.0}"
: "${ELK_REPORT_WEB_PORT:=5602}"
: "${LS_PARSE_JSON_MESSAGE:=false}"
: "${LS_JSON_SOURCE_FIELD:=message}"
: "${LS_JSON_TARGET_FIELD:=}"
: "${LS_DATE_SOURCE_FIELD:=}"
: "${LS_DATE_MATCH:=}"
: "${LS_DATE_TARGET_FIELD:=@timestamp}"
: "${LS_DATE_TIMEZONE:=Asia/Seoul}"
: "${LS_DROP_EMPTY_MESSAGE:=false}"
: "${LS_CUSTOM_FILTER_FILE:=}"
: "${LS_STDOUT_DEBUG:=false}"

: "${INDEX_PREFIX:=network-log}"
: "${INDEX_MODE:=daily}"
# Older elk.env files do not declare a storage mode; retain their original behavior.
: "${ES_INDEX_MODE:=standard}"
: "${INDEX_DATE_PATTERN:=YYYY.MM.dd}"
: "${INDEX_TEMPLATE_NAME:=${INDEX_PREFIX}-template}"
: "${INDEX_TEMPLATE_PATTERNS:=}"
: "${INDEX_TEMPLATE_PRIORITY:=200}"
: "${INDEX_NUMBER_OF_SHARDS:=1}"
: "${INDEX_NUMBER_OF_REPLICAS:=0}"
: "${INDEX_REFRESH_INTERVAL:=5s}"
: "${INDEX_TOTAL_FIELDS_LIMIT:=2000}"
: "${INDEX_MAPPING_FILE:=}"
: "${ILM_POLICY_NAME:=${INDEX_PREFIX}-ilm}"
: "${ILM_DELETE_ENABLED:=true}"
: "${ILM_DELETE_MIN_AGE:=90d}"
: "${ILM_APPLY_TO_EXISTING:=false}"
: "${ILM_EXISTING_INDEX_PATTERNS:=}"
: "${ILM_WARM_ENABLED:=false}"
: "${ILM_WARM_MIN_AGE:=7d}"
: "${ILM_WARM_READONLY:=true}"
: "${ILM_WARM_FORCE_MERGE:=false}"
: "${ILM_WARM_FORCE_MERGE_SEGMENTS:=1}"
: "${ILM_ROLLOVER_ALIAS:=${INDEX_PREFIX}}"
: "${ILM_ROLLOVER_PATTERN:=000001}"
: "${ILM_ROLLOVER_MAX_AGE:=1d}"
: "${ILM_ROLLOVER_MAX_PRIMARY_SHARD_SIZE:=50gb}"
: "${ILM_ROLLOVER_MAX_DOCS:=}"

: "${SNAPSHOT_REPO_ENABLED:=false}"
: "${SNAPSHOT_REPO_NAME:=local-backup}"
: "${SNAPSHOT_REPO_PATH:=/backup/elasticsearch}"
: "${SNAPSHOT_COMPRESS:=true}"
: "${SNAPSHOT_READONLY:=false}"
: "${SLM_POLICY_ENABLED:=false}"
: "${SLM_POLICY_NAME:=daily-snapshot}"
: "${SLM_SCHEDULE:=0 30 1 * * ?}"
: "${SLM_SNAPSHOT_NAME:=<elk-snap-{now/d}>}"
: "${SLM_INDICES:=${INDEX_PREFIX}-*}"
: "${SLM_IGNORE_UNAVAILABLE:=true}"
: "${SLM_INCLUDE_GLOBAL_STATE:=false}"
: "${SLM_RETENTION_EXPIRE_AFTER:=30d}"
: "${SLM_RETENTION_MIN_COUNT:=3}"
: "${SLM_RETENTION_MAX_COUNT:=50}"

: "${UFW_MANAGE:=false}"
: "${UFW_ENABLE_IF_INACTIVE:=false}"
: "${UFW_ADD_RULES_IF_ACTIVE:=true}"
: "${UFW_KIBANA_ALLOWED_CIDRS:=}"
: "${UFW_NGINX_ALLOWED_CIDRS:=}"
: "${UFW_ELASTICSEARCH_ALLOWED_CIDRS:=}"
: "${UFW_LOGSTASH_ALLOWED_CIDRS:=}"
: "${UFW_FTP_ALLOWED_CIDRS:=}"
: "${UFW_REPORT_ALLOWED_CIDRS:=192.168.0.0/16,10.0.0.0/8}"
: "${ENABLE_SERVICES_ON_BOOT:=true}"
: "${START_SERVICES_AFTER_INSTALL:=true}"
: "${WAIT_TIMEOUT_SECONDS:=180}"
: "${CREATE_TEST_EVENT:=false}"
: "${TEST_EVENT_MESSAGE:=ELK auto installer test event}"
: "${POST_INSTALL_SCRIPT:=}"

mkdir -p "$STATE_DIR" "$BACKUP_DIR" "$(dirname "$INSTALL_LOG")"
touch "$INSTALL_LOG"
chmod 600 "$INSTALL_LOG"

# 설치 시작 시 실제 제어 TTY가 있는 경우에만 fd 9를 확보한다.
# systemd-run/nohup/cron 환경에서는 /dev/tty 노드가 존재하고 -w 검사도 통과할 수 있지만
# 실제 open()은 ENXIO("No such device or address")로 실패할 수 있으므로
# 이후에는 /dev/tty를 다시 직접 열지 않는다.
PROGRESS_TTY_FD=""
if [[ -t 1 ]]; then
  if exec 9>/dev/tty 2>/dev/null; then
    PROGRESS_TTY_FD="9"
  fi
fi

# >>> elk-color-wiring (start)
# v2.9.4: 화면 출력만 색을 입힌다. 로그 파일($INSTALL_LOG)에는 색 없는 글자만 남는다.
#   ELK_COLOR=auto(기본: 터미널일 때만)|always|never, NO_COLOR=1 이면 끔
if [[ -f "$SCRIPT_DIR/elk-color.sh" ]]; then
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/elk-color.sh"
else
  ELK_COLOR_ON=0
  elk_color_init() { :; }
  elk_paint_stream() { cat; }
  elk_legend() { :; }
  elk_banner() { local kind="$1" title="$2" bar g=""; shift 2; [[ "$kind" == ok ]] && g="✔ "; [[ "$kind" == fail ]] && g="✖ "; bar="$(printf '%*s' 79 '')"; if [[ "$kind" == fail ]]; then bar="${bar// /!}"; else bar="${bar// /=}"; fi; echo "$bar"; echo " ${g}${title}"; local l; for l in "$@"; do echo " $l"; done; echo "$bar"; }
fi
elk_color_init
elk_legend          # 색 안내는 화면에만 한 번 보여 준다(로그 파일에는 남기지 않음)
if (( ELK_COLOR_ON )); then
  exec > >(tee -a "$INSTALL_LOG" | elk_paint_stream) 2>&1
  ELK_STREAM_PAINTED=1
else
  exec > >(tee -a "$INSTALL_LOG") 2>&1
fi
# <<< elk-color-wiring (end)

# ----------------------------- helpers -----------------------------
_ts() { date '+%Y-%m-%d %H:%M:%S'; }
log()  { echo "[$(_ts)] [INFO] $*"; }
warn() { echo "[$(_ts)] [WARN] $*"; }
die()  { _ELK_LAST_ERROR="$*"; echo "[$(_ts)] [ERROR] $*" >&2; exit 1; }
ok_msg() { echo "[$(_ts)] [OK] $*"; }
istrue() { [[ "${1,,}" =~ ^(1|true|yes|y|on)$ ]]; }

# >>> elk-fail-banner (start)
# v2.9.4: 설치가 중간에 끝나면(die 또는 예상 못 한 명령 실패) 빨간 실패 상자로 원인/로그 위치/다음 조치를 보여 준다.
ELK_DONE=0; _ELK_LAST_ERROR=""; _ELK_ERR_CMD=""; _ELK_ERR_LINE=""; _ELK_ERR_FN=""
trap '_ELK_ERR_LINE="$LINENO"; _ELK_ERR_CMD="$BASH_COMMAND"; _ELK_ERR_FN="${FUNCNAME[*]:-}"' ERR
_elk_on_exit() {
  local rc="$1" why=""
  trap - EXIT ERR
  if (( rc == 0 && ELK_DONE == 0 )) && [[ "$RUN_MODE" != --validate && "$RUN_MODE" != validate ]]; then
    rc=1
    _ELK_LAST_ERROR="설치 완료 검증에 도달하지 않은 채 설치 프로세스가 종료되었습니다."
  fi
  if (( rc != 0 )); then
    why="$_ELK_LAST_ERROR"
    if [[ -z "$why" ]]; then
      local fn="${_ELK_ERR_FN//$'\n'/ }"; fn="${fn//$'\t'/ }"; fn="${fn// / ← }"; fn="${fn% ← main}"; [[ "$fn" == "main" ]] && fn=""
      why="명령 실패: ${_ELK_ERR_CMD:-알 수 없음} (install-elk.sh ${_ELK_ERR_LINE:-?}번째 줄${fn:+, 함수 $fn})"
    fi
    elk_banner fail "ELK 설치 실패 (종료 코드 $rc)" "원인: ${why:0:300}" "로그: $INSTALL_LOG" "다음 조치: 위 [ERROR] 줄과 바로 앞 로그를 확인한 뒤 같은 설치 파일을 다시 실행하세요. (다시 실행해도 안전합니다)"
    sleep 0.4
  elif (( ELK_DONE == 1 )); then
    sleep 0.4
  fi
  exit "$rc"
}
trap '_elk_on_exit $?' EXIT
# <<< elk-fail-banner (end)


progress_tty() {
  # 실제 제어 TTY가 확보된 경우에만 그 fd로 갱신한다.
  # 분리 실행(systemd-run)에서는 일반 stdout으로 기록하여 원격 모니터가 읽을 수 있게 한다.
  if [[ "${PROGRESS_TTY_FD:-}" == "9" ]]; then
    printf '%b' "$*" >&9
  else
    printf '%b' "$*"
  fi
}

progress_bar_line() {
  local pct_raw="${1:-0}" label="${2:-진행 중}" detail="${3:-}" width="${INSTALL_PROGRESS_BAR_WIDTH:-30}"
  istrue "$INSTALL_PROGRESS_ENABLED" || return 0
  local pct filled empty bar1 bar2
  pct="${pct_raw%%.*}"
  [[ "$pct" =~ ^[0-9]+$ ]] || pct=0
  (( pct < 0 )) && pct=0
  (( pct > 100 )) && pct=100
  [[ "$width" =~ ^[0-9]+$ ]] || width=30
  (( width < 10 )) && width=10
  (( width > 60 )) && width=60
  filled=$(( pct * width / 100 ))
  empty=$(( width - filled ))
  printf -v bar1 '%*s' "$filled" ''
  printf -v bar2 '%*s' "$empty" ''
  bar1="${bar1// /#}"
  bar2="${bar2// /-}"
  # 실제 터미널에서는 한 줄을 갱신하고, systemd/nohup 같은 비대화형 실행에서는
  # 원격 모니터가 진행률을 읽을 수 있도록 각 상태를 새 줄로 기록한다.
  if [[ "${PROGRESS_TTY_FD:-}" == "9" ]]; then
    progress_tty "\r\033[K[${label}] [${bar1}${bar2}] ${pct}% ${detail}"
  else
    printf '[%s] [%s%s] %s%% %s\n' "$label" "$bar1" "$bar2" "$pct" "$detail"
  fi
}

progress_done_line() {
  local label="${1:-완료}" detail="${2:-}"
  istrue "$INSTALL_PROGRESS_ENABLED" || return 0
  progress_bar_line 100 "$label" "$detail"
  progress_tty "\n"
}

overall_progress() {
  local pct="${1:-0}" detail="${2:-}"
  istrue "$INSTALL_PROGRESS_ENABLED" || return 0
  progress_bar_line "$pct" "전체" "$detail"
  progress_tty "\n"
}

apt_status_parser() {
  # APT::Status-Fd 형식: dlstatus:id:percent:text / pmstatus:pkg:percent:text
  local phase="${1:-APT}" line kind ident pct msg last_key=""
  while IFS= read -r line; do
    kind="${line%%:*}"
    case "$kind" in
      dlstatus|pmstatus)
        IFS=':' read -r kind ident pct msg <<< "$line"
        local p_int="${pct%%.*}" key
        [[ "$p_int" =~ ^[0-9]+$ ]] || p_int=0
        if [[ "$kind" == "dlstatus" ]]; then
          key="D:${p_int}:${msg}"
          if [[ "$key" != "$last_key" ]]; then
            progress_bar_line "$p_int" "다운로드" "${phase} - ${msg}"
            last_key="$key"
          fi
        else
          key="I:${p_int}:${msg}"
          if [[ "$key" != "$last_key" ]]; then
            progress_bar_line "$p_int" "설치" "${phase} - ${msg}"
            last_key="$key"
          fi
        fi
        ;;
      pmerror)
        progress_tty "\n[APT ERROR] ${line}\n"
        ;;
    esac
  done
  istrue "$INSTALL_PROGRESS_ENABLED" && progress_tty "\n"
}

# Ubuntu unattended-upgrades may hold dpkg/apt locks while the installer starts.
# DPkg::Lock::Timeout asks apt itself to wait; never remove lock files or kill
# the update process. Refresh apt metadata when apt fetches an expired .deb URL.
apt_update_safe() {
  local label="${1:-APT 패키지 목록 갱신}"
  log "$label (dpkg 잠금 대기 최대 ${APT_LOCK_TIMEOUT}초)"
  if ! DEBIAN_FRONTEND=noninteractive apt-get \
      -o APT::Update::Error-Mode=any \
      -o DPkg::Lock::Timeout="${APT_LOCK_TIMEOUT}" \
      -o Acquire::Retries="${APT_RETRIES}" \
      -o Acquire::http::Timeout="${APT_CONNECT_TIMEOUT}" \
      -o Acquire::https::Timeout="${APT_CONNECT_TIMEOUT}" \
      update; then
    echo "[ERROR] APT 패키지 목록 전체 갱신 실패: $label" >&2
    echo "  일부 저장소만 실패해도 이전 패키지 목록으로 설치를 진행하지 않습니다." >&2
    echo "  위 출력에서 Err:/W: Failed to fetch 항목(저장소 주소, DNS, 프록시, 404)을 확인하세요." >&2
    echo "  확인: sudo apt-get -o APT::Update::Error-Mode=any update" >&2
    echo "  확인: sudo systemctl status apt-daily-upgrade.service --no-pager" >&2
    echo "  저장소 오류를 해결한 후 같은 OneClick 설치 파일로 다시 실행하세요." >&2
    return 100
  fi
}

apt_install_progress() {
  local label="$1"; shift
  local -a pkgs=("$@")
  local attempt=0 max_404="$APT_404_REFRESH_RETRIES" rc=0 temp_log=""
  if [[ ! "$APT_LOCK_TIMEOUT" =~ ^[0-9]+$ ]] || (( APT_LOCK_TIMEOUT < 1 )); then
    die "APT_LOCK_TIMEOUT은 1초 이상의 정수여야 합니다: $APT_LOCK_TIMEOUT"
  fi
  if [[ ! "$max_404" =~ ^[0-9]+$ ]] || (( max_404 > 5 )); then
    die "APT_404_REFRESH_RETRIES는 0~5 사이 정수여야 합니다: $max_404"
  fi
  temp_log="$(mktemp /tmp/elk-apt-install.XXXXXXXX)"
  while :; do
    attempt=$((attempt + 1))
    log "[APT] $label: ${pkgs[*]} (시도 $attempt/$((max_404 + 1)), dpkg 잠금 대기 최대 ${APT_LOCK_TIMEOUT}초)"
    : > "$temp_log"
    if istrue "$APT_PROGRESS_ENABLED"; then
      if DEBIAN_FRONTEND=noninteractive apt-get \
          -o DPkg::Lock::Timeout="${APT_LOCK_TIMEOUT}" \
          -o APT::Status-Fd=3 \
          -o Dpkg::Progress-Fancy=0 \
          -o APT::Color=0 \
          -o Acquire::Retries="${APT_RETRIES}" \
          -o Acquire::http::Timeout="${APT_CONNECT_TIMEOUT}" \
          -o Acquire::https::Timeout="${APT_CONNECT_TIMEOUT}" \
          install -y "${pkgs[@]}" \
          3> >(apt_status_parser "$label") 2>&1 | tee "$temp_log"; then
        rm -f -- "$temp_log"
        progress_done_line "설치" "$label 완료"
        return 0
      else
        rc=$?
      fi
    else
      if DEBIAN_FRONTEND=noninteractive apt-get \
          -o DPkg::Lock::Timeout="${APT_LOCK_TIMEOUT}" \
          -o Acquire::Retries="${APT_RETRIES}" \
          -o Acquire::http::Timeout="${APT_CONNECT_TIMEOUT}" \
          -o Acquire::https::Timeout="${APT_CONNECT_TIMEOUT}" \
          install -y "${pkgs[@]}" 2>&1 | tee "$temp_log"; then
        rm -f -- "$temp_log"
        return 0
      else
        rc=$?
      fi
    fi
    if grep -qiE '(404[[:space:]]+Not[[:space:]]+Found|Failed to fetch.*404)' "$temp_log" && (( attempt <= max_404 )); then
      warn "[APT 404 자동 복구] 다운로드할 .deb 파일이 저장소에 없습니다. 패키지 목록을 새로고침하고 재시도합니다. ($attempt/$max_404)"
      if ! apt_update_safe "APT 404 복구용 패키지 목록 새로고침"; then
        rm -f -- "$temp_log"
        return 100
      fi
      continue
    fi
    if grep -qiE '(Could not get lock|Unable to acquire the dpkg frontend lock|Could not open lock file|is another process using it)' "$temp_log"; then
      echo "[ERROR] APT 잠금 대기 시간(${APT_LOCK_TIMEOUT}초)을 초과했거나 다른 APT 작업이 진행 중입니다." >&2
      echo "  확인: sudo systemctl status apt-daily-upgrade.service --no-pager" >&2
      echo "  확인: ps -eo pid,etime,cmd | grep -E 'apt|dpkg|unattended'" >&2
      echo "  잠금 파일을 삭제하거나 unattended-upgrades를 강제 종료하지 마세요." >&2
    elif grep -qi '404[[:space:]]*Not Found' "$temp_log"; then
      echo "[ERROR] APT 404가 패키지 목록 재갱신 후에도 계속 발생합니다." >&2
      echo "  확인: sudo apt-get update" >&2
      echo "  확인: apt-cache policy ${pkgs[0]}" >&2
      echo "  원인 후보: Ubuntu 미러 동기화 지연, 보안 저장소 주소/프록시 캐시 불일치" >&2
    fi
    rm -f -- "$temp_log"
    return "$rc"
  done
}

backup_file() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  local safe ts
  safe="$(echo "$f" | sed 's#/#_#g; s/^_//')"
  ts="$(date '+%Y%m%d-%H%M%S')"
  cp -a "$f" "$BACKUP_DIR/${safe}.${ts}.bak"
}

# ---- v2.9.4: ProxySG MAIN/SSL 로그 포맷(ELFF) -> Logstash csv columns --------------------------------
# 규칙: date->log_date, time->log_time, 그 밖의 필드는 소문자로 바꾸고 영문/숫자 이외의 연속 문자를 _ 로 바꿈
#       (예: cs(Referer)->cs_referer, rs(Content-Type)->rs_content_type, c-ip->c_ip). 이름이 겹치면 _2, _3 ... 을 붙임.
elff_columns() {
  local fmt="$1" tok col base n
  local -A seen=()
  local IFS=$' \t\n'
  for tok in $fmt; do
    case "$tok" in
      date) col="log_date" ;;
      time) col="log_time" ;;
      *) col="$(printf '%s' "$tok" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C sed -E 's/[^a-z0-9]+/_/g; s/^_+//; s/_+$//')" ;;
    esac
    [[ -n "$col" ]] || col="field"
    base="$col"; n=1
    while [[ -n "${seen[$col]:-}" ]]; do n=$((n+1)); col="${base}_${n}"; done
    seen[$col]=1
    printf '%s\n' "$col"
  done
}
proxysg_columns_block() {
  local cols=() i
  mapfile -t cols < <(elff_columns "$1")
  for i in "${!cols[@]}"; do
    if (( i < ${#cols[@]} - 1 )); then printf '          "%s",\n' "${cols[i]}"; else printf '          "%s"\n' "${cols[i]}"; fi
  done
}
render_proxysg_filter() {
  local tpl="$1" line skip=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      "# @@PROXYSG_CLOUD_BEGIN@@") istrue "$PROXYSG_CLOUD_ENABLED" || skip=1; continue ;;
      "# @@PROXYSG_CLOUD_END@@")   skip=0; continue ;;
    esac
    (( skip )) && continue
    case "$line" in
      "@@PROXYSG_MAIN_COLUMNS@@")  proxysg_columns_block "$PROXYSG_MAIN_LOG_FORMAT" ;;
      "@@PROXYSG_SSL_COLUMNS@@")   proxysg_columns_block "$PROXYSG_SSL_LOG_FORMAT" ;;
      "@@PROXYSG_CLOUD_COLUMNS@@") proxysg_columns_block "$PROXYSG_CLOUD_LOG_FORMAT" ;;
      *) line="${line//@@ELK_TIMEZONE@@/${TIMEZONE:-Asia/Seoul}}"; printf '%s\n' "$line" ;;
    esac
  done <"$tpl"
}

random_secret() {
  openssl rand -hex 24
}

save_secret() {
  local key="$1" val="$2"
  mkdir -p "$(dirname "$SECRETS_FILE")"
  touch "$SECRETS_FILE"
  chmod 600 "$SECRETS_FILE"
  if grep -qE "^${key}=" "$SECRETS_FILE" 2>/dev/null; then
    sed -i "/^${key}=/d" "$SECRETS_FILE"
  fi
  printf '%s=%q\n' "$key" "$val" >> "$SECRETS_FILE"
}

load_saved_secret() {
  local key="$1"
  [[ -f "$SECRETS_FILE" ]] || return 1
  local line
  line="$(grep -E "^${key}=" "$SECRETS_FILE" | tail -n1 || true)"
  [[ -n "$line" ]] || return 1
  local val="${line#*=}"
  eval "printf '%s' ${val}"
}

csv_to_json_array() {
  local csv="$1"
  if [[ -z "$csv" ]]; then echo '[]'; return; fi
  printf '%s' "$csv" | jq -R 'split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length>0))'
}

csv_to_ls_array() {
  local csv="$1" first=1 item out="["
  IFS=',' read -ra arr <<< "$csv"
  for item in "${arr[@]}"; do
    item="$(echo "$item" | xargs)"
    [[ -n "$item" ]] || continue
    item="${item//\\/\\\\}"
    item="${item//\"/\\\"}"
    if (( first )); then first=0; else out+=", "; fi
    out+="\"${item}\""
  done
  out+="]"
  printf '%s' "$out"
}

validate_codec() {
  case "$1" in plain|json|json_lines) return 0 ;; *) die "지원하지 않는 codec: $1 (plain/json/json_lines)" ;; esac
}

wait_for_http_code() {
  local url="$1" cacert="${2:-}" expected_re="${3:-200|401}" elapsed=0 code
  while (( elapsed < WAIT_TIMEOUT_SECONDS )); do
    # v2.9.4: -s (not -sS) so connection-refused errors while the service is still starting
    # are not printed as scary curl messages; a short progress line is logged instead.
    if [[ -n "$cacert" && -f "$cacert" ]]; then
      code="$(curl -s --connect-timeout 3 --max-time 5 --cacert "$cacert" -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)"
    elif [[ "$url" == https://* && -n "$cacert" ]]; then
      # Wait for the CA file instead of bypassing certificate verification.
      code=000
    else
      code="$(curl -s --connect-timeout 3 --max-time 5 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)"
    fi
    if [[ "$code" =~ ^(${expected_re})$ ]]; then return 0; fi
    if (( elapsed > 0 && elapsed % 15 == 0 )); then
      log "서비스 기동 대기 중: ${url} (${elapsed}/${WAIT_TIMEOUT_SECONDS}초)"
    fi
    sleep 3; elapsed=$((elapsed+3))
  done
  return 1
}

ES_CA="/etc/elasticsearch/certs/http_ca.crt"
ES_TLS_PEM=false
# 실행 중인 Elasticsearch 프로토콜은 설치/재실행 상태에 따라 달라질 수 있어 자동 탐지한다.
ES_LOCAL_URL="https://127.0.0.1:${ES_HTTP_PORT}"

detect_es_local_url() {
  local port https_code http_code
  local ports=("$ES_HTTP_PORT")
  [[ "$ES_HTTP_PORT" == "9200" ]] || ports+=("9200")
  for port in "${ports[@]}"; do
    local https_args=(-sS -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "https://127.0.0.1:${port}")
    [[ -f "$ES_CA" ]] && https_args+=(--cacert "$ES_CA")
    https_code="$(curl "${https_args[@]}" 2>/dev/null || true)"
    if [[ "$https_code" =~ ^(200|401|403)$ ]]; then
      ES_LOCAL_URL="https://127.0.0.1:${port}"
      return 0
    fi
    http_code="$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 2 --max-time 3 "http://127.0.0.1:${port}" 2>/dev/null || true)"
    if [[ "$http_code" =~ ^(200|401|403)$ ]]; then
      ES_LOCAL_URL="http://127.0.0.1:${port}"
      return 0
    fi
  done
  return 1
}
es_curl() {
  local method="$1" path="$2" body="${3:-}" pw="${4:-$ELASTIC_PASSWORD}"
  local args=(-sS -X "$method" "${ES_LOCAL_URL}${path}" -H 'Content-Type: application/json')
  if istrue "$ES_SECURITY_ENABLED"; then
    args+=( -u "${ELASTIC_USERNAME}:${pw}" )
  fi
  if [[ "$ES_LOCAL_URL" == https://* && -f "$ES_CA" ]]; then
    args+=( --cacert "$ES_CA" )
  fi
  [[ -n "$body" ]] && args+=( -d "$body" )
  curl "${args[@]}"
}

es_http_code() {
  local method="$1" path="$2" pw="${3:-$ELASTIC_PASSWORD}"
  local args=(-sS -o /dev/null -w '%{http_code}' -X "$method" "${ES_LOCAL_URL}${path}")
  if istrue "$ES_SECURITY_ENABLED"; then args+=( -u "${ELASTIC_USERNAME}:${pw}" ); fi
  if [[ "$ES_LOCAL_URL" == https://* && -f "$ES_CA" ]]; then args+=( --cacert "$ES_CA" ); fi
  curl "${args[@]}" || true
}

es_tls_diagnostics() {
  warn "Elasticsearch TLS/연결 진단: UTC $(date -u '+%F %T UTC')"
  timedatectl status >&2 || true
  if [[ -f "$ES_CA" ]]; then
    log "Elasticsearch CA 유효기간:"
    openssl x509 -in "$ES_CA" -noout -subject -issuer -dates >&2 || true
  fi
  if [[ "$ES_LOCAL_URL" == https://* ]]; then
    local endpoint="${ES_LOCAL_URL#https://}"; endpoint="${endpoint%%/*}"
    log "Elasticsearch가 실제 제공하는 서버 인증서 유효기간 (진단용):"
    timeout 8 openssl s_client -connect "$endpoint" -servername localhost </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -dates >&2 || true
  fi
}
require_es_auth_transport() {
  local output rc=0
  local args=(-sS --noproxy '*' --connect-timeout 3 --max-time 10 -o /dev/null -w '%{http_code}' "$ES_LOCAL_URL/_security/_authenticate")
  if [[ "$ES_LOCAL_URL" == https://* ]]; then
    [[ -f "$ES_CA" ]] || die "Elasticsearch CA 인증서 없음: $ES_CA"
    args+=(--cacert "$ES_CA")
  fi
  output="$(curl "${args[@]}" 2>&1)" || rc=$?
  if (( rc != 0 )) || [[ ! "$output" =~ ^(200|401)$ ]]; then
    es_tls_diagnostics
    if (( rc == 60 )); then
      die "Elasticsearch TLS 인증서 검증 실패 (curl 60): $output. 서버 UTC 및 인증서 Not Before/Not After 확인. 비밀번호 재설정하지 않습니다."
    fi
    die "Elasticsearch 인증 API 연결 실패 (curl=$rc, 결과=$output). 비밀번호 재설정하지 않습니다."
  fi
}
es_auth_ok() {
  local pw="$1" code
  if ! istrue "$ES_SECURITY_ENABLED"; then return 0; fi
  local args=(-sS --noproxy '*' --connect-timeout 3 --max-time 10 -o /dev/null -w '%{http_code}' -u "${ELASTIC_USERNAME}:${pw}" "${ES_LOCAL_URL}/_security/_authenticate")
  if [[ "$ES_LOCAL_URL" == https://* && -f "$ES_CA" ]]; then args+=( --cacert "$ES_CA" ); fi
  local rc=0
  code="$(curl "${args[@]}")" || rc=$?
  if (( rc != 0 )) || [[ ! "$code" =~ ^(200|401)$ ]]; then
    es_tls_diagnostics
    die "elastic 인증 API 통신 실패 (curl=$rc HTTP=${code:-000}). 비밀번호 오류로 간주하지 않습니다."
  fi
  [[ "$code" == "200" ]]
}

wait_for_es_auth() {
  local pw="$1" timeout="${2:-$WAIT_TIMEOUT_SECONDS}" elapsed=0 code="000"
  if ! istrue "$ES_SECURITY_ENABLED"; then return 0; fi
  while (( elapsed < timeout )); do
    code="$(es_http_code GET "/_security/_authenticate" "$pw")"
    if [[ "$code" == "200" ]]; then
      return 0
    fi
    if (( elapsed == 0 || elapsed % 15 == 0 )); then
      log "elastic 인증 준비 대기 중: HTTP ${code} (${elapsed}/${timeout}초)"
    fi
    sleep 3
    elapsed=$((elapsed+3))
  done
  ES_AUTH_LAST_CODE="$code"
  return 1
}

# ProxySG MAIN/SSL 전용 프로필. 일반 고급구성과 충돌하지 않도록 명시적으로 켠 경우에만 적용합니다.
if istrue "$PROXYSG_FLOW_ENABLED"; then
  LOGSTASH_PROFILE="proxysg"
  LS_TCP_ENABLED="false"
  LS_UDP_ENABLED="false"
  LS_SYSLOG_ENABLED="false"
  LS_BEATS_ENABLED="false"
  LS_HTTP_ENABLED="false"
  LS_FILE_ENABLED="false"
  FILE_INGEST_MANAGER_ENABLED="false"
  FTP_INTEGRATE_FILE_INGEST="false"
  INDEX_MODE="daily"
  INDEX_TEMPLATE_NAME="$PROXYSG_INDEX_TEMPLATE_NAME"
  INDEX_TEMPLATE_PATTERNS="${PROXYSG_MAIN_INDEX_PREFIX}-*,${PROXYSG_SSL_INDEX_PREFIX}-*"
  if istrue "$PROXYSG_CLOUD_ENABLED"; then INDEX_TEMPLATE_PATTERNS="${INDEX_TEMPLATE_PATTERNS},${PROXYSG_CLOUD_INDEX_PREFIX}-*"; fi
  ILM_POLICY_NAME="$PROXYSG_ILM_POLICY_NAME"
  [[ -n "$ILM_EXISTING_INDEX_PATTERNS" ]] || ILM_EXISTING_INDEX_PATTERNS="$INDEX_TEMPLATE_PATTERNS"
fi
# Nginx Reverse Proxy 사용 시 Kibana 5601을 외부에 직접 노출하지 않습니다.
if istrue "$INSTALL_NGINX" && [[ "$KIBANA_SERVER_HOST" == "0.0.0.0" ]]; then KIBANA_SERVER_HOST="127.0.0.1"; fi
if istrue "$INSTALL_NGINX" && [[ -z "$NGINX_PROXY_PORT" ]]; then NGINX_PROXY_PORT="$KIBANA_SERVER_PORT"; fi

# FTP 업로드 경로와 Managed File Ingest를 하나의 흐름으로 사용할 때 source를 자동 정렬합니다.
if istrue "$INSTALL_FTP_SERVER" && istrue "$FTP_INTEGRATE_FILE_INGEST" && istrue "$FILE_INGEST_MANAGER_ENABLED"; then
  FILE_INGEST_SOURCE_DIRS="$FTP_UPLOAD_DIR"
  FILE_INGEST_SOURCE_OWNER="$FTP_USER"
  FILE_INGEST_SOURCE_GROUP="$FTP_GROUP"
  FILE_INGEST_SOURCE_MODE="$FTP_UPLOAD_MODE"
fi

# Managed file ingest를 사용하면 Logstash file input을 안전한 read-mode 스테이징 경로로 강제합니다.
if istrue "$FILE_INGEST_MANAGER_ENABLED"; then
  LS_FILE_ENABLED="true"
  LS_FILE_MODE="read"
  LS_FILE_PATHS="${FILE_INGEST_STAGING_DIR}/*.ready"
  LS_FILE_EXCLUDE=""
  LS_FILE_START_POSITION="beginning"
  LS_FILE_COMPLETED_ACTION="log"
  LS_FILE_COMPLETED_LOG_PATH="$FILE_INGEST_COMPLETED_LOG"
fi

validate_secret_min() {
  local key="$1" value="${2:-}" min="$3" note="${4:-}"
  [[ -z "$value" ]] && return 0
  if (( ${#value} < min )); then
    die "${key}는 직접 입력할 경우 최소 ${min}자 이상이어야 합니다.${note:+ $note} 비워두면 설치기가 안전한 값을 자동 생성합니다."
  fi
}

validate_abs_path() {
  local key="$1" value="${2:-}"
  [[ -n "$value" && "$value" == /* ]] || die "${key}는 / 로 시작하는 절대경로여야 합니다: ${value:-<빈 값>}"
}

validate_port() {
  local key="$1" value="${2:-}"
  [[ "$value" =~ ^[0-9]+$ ]] && (( value >= 1 && value <= 65535 )) || die "${key}는 1~65535 범위의 포트 번호여야 합니다: ${value:-<빈 값>}"
}

validate_env() {
  # 서버 변경 전에 먼저 실패하도록 계정/비밀번호/경로의 하드 조건을 검증합니다.
  # Elasticsearch native user password API: 직접 입력 시 최소 6자. 빈 값은 자동 생성.
  if istrue "$INSTALL_ELASTICSEARCH" && istrue "$ES_SECURITY_ENABLED"; then
    validate_secret_min "ELASTIC_PASSWORD" "$ELASTIC_PASSWORD" 6 "(Elasticsearch 계정 정책)"
    [[ -n "$ELASTIC_USERNAME" ]] || die "ELASTIC_USERNAME(Elasticsearch 관리자 ID)이 비어 있습니다."
    # 내장 superuser 'elastic'은 이름 변경/삭제가 불가능하다. 신규 설치는 이 계정으로 bootstrap 하므로
    # 다른 이름은 이미 같은 이름의 superuser가 있는 기존 클러스터에 재배포할 때만 허용한다.
    if [[ "$ELASTIC_USERNAME" != "elastic" ]] && ! dpkg -s elasticsearch >/dev/null 2>&1; then
      die "ELASTIC_USERNAME='${ELASTIC_USERNAME}': 신규 설치에서는 내장 관리자 계정 'elastic'을 사용해야 합니다. 별도 관리자 계정은 Kibana '초기 사용자 자동 생성'(Role: superuser)으로 만드세요."
    fi
  fi
  if istrue "$INSTALL_LOGSTASH"; then
    validate_secret_min "LOGSTASH_ES_PASSWORD" "$LOGSTASH_ES_PASSWORD" 6 "(Elasticsearch native user 계정 정책)"
    [[ -n "$LOGSTASH_ES_USERNAME" ]] || die "LOGSTASH_ES_USERNAME이 비어 있습니다."
  fi
  if istrue "$KIBANA_CREATE_INITIAL_USER"; then
    validate_secret_min "KIBANA_INITIAL_USER_PASSWORD" "$KIBANA_INITIAL_USER_PASSWORD" 6 "(Elasticsearch native user 계정 정책)"
    [[ -n "$KIBANA_INITIAL_USER_NAME" ]] || die "KIBANA_INITIAL_USER_NAME이 비어 있습니다."
    [[ -n "$KIBANA_INITIAL_USER_ROLES" ]] || die "KIBANA_INITIAL_USER_ROLES가 비어 있습니다."
  fi
  if istrue "$INSTALL_FTP_SERVER"; then
    # Ubuntu 환경별 PAM 정책 차이를 피하기 위해 사용자 지정 FTP 비밀번호는 최소 8자로 제한합니다.
    validate_secret_min "FTP_PASSWORD" "$FTP_PASSWORD" 8 "(Ubuntu 계정 정책 호환을 위한 Wizard 기준)"
  fi
  if istrue "$INSTALL_KIBANA" && [[ -n "$KIBANA_SESSION_IDLE_TIMEOUT" ]]; then
    [[ "$KIBANA_SESSION_IDLE_TIMEOUT" =~ ^[0-9]+(ms|s|m|h|d|w|M|Y)$ ]] \
      || die "KIBANA_SESSION_IDLE_TIMEOUT 형식 오류: '${KIBANA_SESSION_IDLE_TIMEOUT}' (예: 30m, 8h, 7d)"
  fi
  if istrue "$INSTALL_KIBANA"; then
    validate_secret_min "KIBANA_SECURITY_ENCRYPTION_KEY" "$KIBANA_SECURITY_ENCRYPTION_KEY" 32 "(Kibana encryption key)"
    validate_secret_min "KIBANA_REPORTING_ENCRYPTION_KEY" "$KIBANA_REPORTING_ENCRYPTION_KEY" 32 "(Kibana encryption key)"
    validate_secret_min "KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY" "$KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY" 32 "(Kibana encryption key)"
  fi

  validate_abs_path "ES_PATH_DATA" "$ES_PATH_DATA"
  validate_abs_path "ES_PATH_LOGS" "$ES_PATH_LOGS"
  validate_port "ES_HTTP_PORT" "$ES_HTTP_PORT"
  validate_port "KIBANA_SERVER_PORT" "$KIBANA_SERVER_PORT"
  if istrue "$INSTALL_FTP_SERVER"; then validate_port "FTP_LISTEN_PORT" "$FTP_LISTEN_PORT"; fi
  if istrue "$ELK_REPORT_WEB_ENABLED"; then
    validate_port "ELK_REPORT_WEB_PORT" "$ELK_REPORT_WEB_PORT"
    validate_abs_path "ELK_REPORT_HTML_DIR" "$ELK_REPORT_HTML_DIR"
    validate_abs_path "ELK_REPORT_HTML_FILE" "$ELK_REPORT_HTML_FILE"
    [[ -n "$ELK_REPORT_WEB_HOST" ]] || die "ELK_REPORT_WEB_HOST가 비어 있습니다."
  fi

  case "$INDEX_MODE" in daily|rollover|plain) ;; *) die "INDEX_MODE은 daily/rollover/plain 중 하나여야 합니다." ;; esac
  case "$ES_INDEX_MODE" in standard|logsdb|logsdb_columnar) ;; *) die "ES_INDEX_MODE은 standard/logsdb/logsdb_columnar 중 하나여야 합니다." ;; esac
  if istrue "$INSTALL_ELASTICSEARCH" && [[ "$ES_INDEX_MODE" == "logsdb_columnar" && -n "$ELASTIC_VERSION" ]]; then
    if dpkg --compare-versions "$ELASTIC_VERSION" lt 9.5.0; then
      die "LogsDB Columnar는 Elasticsearch 9.5.0 이상이 필요합니다. ELASTIC_VERSION=$ELASTIC_VERSION / ES_INDEX_MODE=$ES_INDEX_MODE"
    fi
  fi
  case "$ES_HEAP_MODE" in auto|fixed) ;; *) die "ES_HEAP_MODE은 auto 또는 fixed여야 합니다." ;; esac
for _d in ES_CA_DAYS ES_CERT_DAYS NGINX_TLS_DAYS; do [[ "${!_d}" =~ ^[0-9]+$ && "${!_d}" -ge 1 && "${!_d}" -le 36500 ]] || die "$_d 는 1~36500 사이의 일수여야 합니다. (예: 7300 = 20년) 현재: ${!_d}"; done
(( ES_CERT_DAYS <= ES_CA_DAYS )) || die "ES_CERT_DAYS(${ES_CERT_DAYS})는 ES_CA_DAYS(${ES_CA_DAYS})보다 길 수 없습니다."
[[ "$SWAP_SIZE_GB" =~ ^[0-9]+$ ]] || die "SWAP_SIZE_GB 는 0(자동) 또는 GB 단위 숫자여야 합니다."
[[ "$SWAP_FILE" == /* ]] || die "SWAP_FILE 은 절대경로여야 합니다."
  case "$ES_DISCOVERY_MODE" in single-node|multi-node) ;; *) die "ES_DISCOVERY_MODE은 single-node 또는 multi-node여야 합니다." ;; esac
  case "$LOGSTASH_PROFILE" in generic|proxysg) ;; *) die "LOGSTASH_PROFILE은 generic 또는 proxysg여야 합니다." ;; esac
  case "$NGINX_TLS_MODE" in selfsigned|existing) ;; *) die "NGINX_TLS_MODE은 selfsigned/existing 중 하나여야 합니다." ;; esac
  validate_codec "$LS_TCP_CODEC"
  validate_codec "$LS_UDP_CODEC"
  validate_codec "$LS_HTTP_CODEC"
  validate_codec "$LS_FILE_CODEC"
  [[ "$INDEX_PREFIX" =~ ^[a-z0-9._-]+$ ]] || die "INDEX_PREFIX는 소문자 영문/숫자/.-_ 조합을 권장합니다: $INDEX_PREFIX"
  if istrue "$INSTALL_FTP_SERVER"; then
    [[ "${FTP_PACKAGE,,}" == "vsftpd" ]] || die "현재 FTP_PACKAGE는 vsftpd만 지원합니다."
    [[ "$FTP_LISTEN_PORT" =~ ^[0-9]+$ ]] && (( FTP_LISTEN_PORT >= 1 && FTP_LISTEN_PORT <= 65535 )) || die "FTP_LISTEN_PORT가 올바르지 않습니다: $FTP_LISTEN_PORT"
    [[ "$FTP_PASV_MIN_PORT" =~ ^[0-9]+$ && "$FTP_PASV_MAX_PORT" =~ ^[0-9]+$ ]] || die "FTP Passive Port는 숫자여야 합니다."
    (( FTP_PASV_MIN_PORT >= 1 && FTP_PASV_MAX_PORT <= 65535 && FTP_PASV_MIN_PORT <= FTP_PASV_MAX_PORT )) || die "FTP Passive Port 범위를 확인하십시오: $FTP_PASV_MIN_PORT-$FTP_PASV_MAX_PORT"
    [[ "$FTP_ROOT_DIR" == /* && "$FTP_UPLOAD_DIR" == /* ]] || die "FTP_ROOT_DIR/FTP_UPLOAD_DIR은 절대경로여야 합니다."
    if istrue "$FTP_CHROOT_LOCAL_USER"; then case "$FTP_UPLOAD_DIR/" in "$FTP_ROOT_DIR"/*) ;; *) die "FTP_CHROOT_LOCAL_USER=true이면 FTP_UPLOAD_DIR은 FTP_ROOT_DIR 아래에 있어야 합니다." ;; esac; fi
    [[ -n "$FTP_USER" && -n "$FTP_GROUP" ]] || die "FTP_USER/FTP_GROUP이 비어 있습니다."
  fi
  if istrue "$FILE_INGEST_MANAGER_ENABLED"; then
    istrue "$INSTALL_LOGSTASH" || die "FILE_INGEST_MANAGER_ENABLED=true이면 INSTALL_LOGSTASH=true가 필요합니다."
    case "${FILE_INGEST_DEDUPE_MODE,,}" in content_sha256|metadata|none) ;; *) die "FILE_INGEST_DEDUPE_MODE은 content_sha256/metadata/none 중 하나여야 합니다." ;; esac
    case "${FILE_INGEST_DUPLICATE_ACTION,,}" in archive|delete|leave) ;; *) die "FILE_INGEST_DUPLICATE_ACTION은 archive/delete/leave 중 하나여야 합니다." ;; esac
    case "${FILE_INGEST_PLAIN_BACKUP_COMPRESSION,,}" in zstd|gzip|xz|none) ;; *) die "FILE_INGEST_PLAIN_BACKUP_COMPRESSION은 zstd/gzip/xz/none 중 하나여야 합니다." ;; esac
  fi
  if istrue "$PROXYSG_CLOUD_ENABLED"; then
    [[ -n "${PROXYSG_CLOUD_API_USERNAME//[[:space:]]/}" ]] || die "Cloud 로그 사용 시 PROXYSG_CLOUD_API_USERNAME(API ID)은 필수입니다."
    [[ -n "$PROXYSG_CLOUD_API_PASSWORD" ]] || die "Cloud 로그 사용 시 PROXYSG_CLOUD_API_PASSWORD는 필수입니다."
    [[ "$PROXYSG_CLOUD_API_URL" =~ ^https:// ]] || die "Cloud 로그 사용 시 PROXYSG_CLOUD_API_URL은 https:// URL이어야 합니다."
    [[ "$PROXYSG_CLOUD_API_LOOKBACK_DAYS" =~ ^[0-9]+$ ]] || die "PROXYSG_CLOUD_API_LOOKBACK_DAYS는 0 이상의 정수여야 합니다."
    (( PROXYSG_CLOUD_API_LOOKBACK_DAYS <= 7 )) || die "Cloud API 조회 기간 설정은 최대 7일입니다. (7일 선택 시 실제 API 요청은 167시간)"
  fi
  if istrue "$PROXYSG_CLOUD_ENABLED" && ! istrue "$PROXYSG_FLOW_ENABLED"; then
    warn "PROXYSG_CLOUD_ENABLED=true이지만 로그 처리 스크립트(PROXYSG_FLOW_ENABLED)가 꺼져 있어 Cloud 수신 폴더 복사는 자동으로 실행되지 않습니다. Cloud 처리 폴더에 파일을 직접 공급해야 합니다."
  fi
  if istrue "$PROXYSG_FLOW_ENABLED"; then
    istrue "$INSTALL_LOGSTASH" || die "PROXYSG_FLOW_ENABLED=true이면 INSTALL_LOGSTASH=true가 필요합니다."
    istrue "$INSTALL_FTP_SERVER" || warn "ProxySG 로그 처리 스크립트를 사용하지만 FTP 서버 설치가 꺼져 있습니다. source 디렉터리에 파일을 별도로 공급해야 합니다."
    _chk_dirs=("$PROXYSG_MAIN_SOURCE_DIR" "$PROXYSG_SSL_SOURCE_DIR" "$PROXYSG_MAIN_BACKUP_DIR" "$PROXYSG_SSL_BACKUP_DIR" "$PROXYSG_MAIN_PROCESS_DIR" "$PROXYSG_SSL_PROCESS_DIR")
    if istrue "$PROXYSG_CLOUD_ENABLED"; then _chk_dirs+=("$PROXYSG_CLOUD_SOURCE_DIR" "$PROXYSG_CLOUD_BACKUP_DIR" "$PROXYSG_CLOUD_PROCESS_DIR"); fi
    for _d in "${_chk_dirs[@]}"; do
      [[ "$_d" == /* ]] || die "PROXYSG_* 디렉터리는 절대경로여야 합니다: $_d"
    done
    # v2.9.4: 로그 종류별 인덱스 Prefix / Data View 이름 검사 (서로 달라야 로그가 섞이지 않는다)
    _pfx=("$PROXYSG_MAIN_INDEX_PREFIX" "$PROXYSG_SSL_INDEX_PREFIX"); _dvn=("$PROXYSG_MAIN_DATA_VIEW_NAME" "$PROXYSG_SSL_DATA_VIEW_NAME")
    if istrue "$PROXYSG_CLOUD_ENABLED"; then _pfx+=("$PROXYSG_CLOUD_INDEX_PREFIX"); _dvn+=("$PROXYSG_CLOUD_DATA_VIEW_NAME"); fi
    for _p in "${_pfx[@]}"; do
      [[ "$_p" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "인덱스 Prefix는 소문자·숫자·-·_·. 만 쓰고 영문/숫자로 시작해야 합니다: '$_p'"
    done
    [[ -z "$(printf '%s\n' "${_pfx[@]}" | sort | uniq -d)" ]] || die "MAIN/SSL/Cloud 인덱스 Prefix는 서로 달라야 합니다: ${_pfx[*]}"
    for _p in "${_dvn[@]}"; do [[ -n "${_p//[[:space:]]/}" ]] || die "Data View 이름이 비어 있습니다."; done
    [[ -z "$(printf '%s\n' "${_dvn[@]}" | sort | uniq -d)" ]] || die "MAIN/SSL/Cloud Data View 이름은 서로 달라야 합니다: ${_dvn[*]}"
    [[ "$PROXYSG_PROCESS_CRON" =~ ^[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+$ ]] || die "PROXYSG_PROCESS_CRON은 5개 필드 cron 형식이어야 합니다. 예: 0 3 * * *"
  fi
  if istrue "$KIBANA_CREATE_PROXYSG_DASHBOARD"; then
    _dash_allowed=" requests_total traffic_total response_avg error_requests requests_timeline user_agent_top server_ip_top status_top client_ip_top username_top host_top category_top filter_result_top action_top method_top application_top threat_risk_top threat_id_top ssl_cert_errors ssl_cipher_strength "
    IFS=',' read -ra _dash_sel <<<"$KIBANA_PROXYSG_DASHBOARD_WIDGETS"
    (( ${#_dash_sel[@]} > 0 )) || die "KIBANA_PROXYSG_DASHBOARD_WIDGETS가 비어 있습니다."
    for _wid in "${_dash_sel[@]}"; do
      _wid="${_wid//[[:space:]]/}"
      [[ -n "$_wid" ]] || continue
      [[ "$_dash_allowed" == *" $_wid "* ]] || die "지원하지 않는 Dashboard 위젯 ID: $_wid"
    done
  fi
  if istrue "$ILM_DELETE_ENABLED" && [[ ! "$ILM_DELETE_MIN_AGE" =~ ^[0-9]+(ms|s|m|h|d|w)$ ]]; then
    die "ILM_DELETE_MIN_AGE 형식이 올바르지 않습니다. 예: 90d (현재: '$ILM_DELETE_MIN_AGE')"
  fi
  if istrue "$INSTALL_LOGSTASH" && [[ "$LOGSTASH_PROFILE" == "proxysg" ]] && istrue "$PROXYSG_CSV_FILTER_ENABLED"; then
    # v2.9.4: MAIN/SSL(/Cloud) 로그 포맷(ELFF 필드 순서)으로 Logstash csv columns를 만든다.
    _fmt_vars=(PROXYSG_MAIN_LOG_FORMAT PROXYSG_SSL_LOG_FORMAT)
    if istrue "$PROXYSG_CLOUD_ENABLED"; then _fmt_vars+=(PROXYSG_CLOUD_LOG_FORMAT); fi
    for _lf in "${_fmt_vars[@]}"; do
      _lv="${!_lf}"
      [[ -n "${_lv//[[:space:]]/}" ]] || die "${_lf}이 비어 있습니다. (ProxySG access log의 #Fields 순서를 공백으로 구분해 입력)"
      [[ "$_lv" =~ ^[A-Za-z0-9_.:()[:space:]-]+$ ]] || die "${_lf}에 허용되지 않는 문자가 있습니다. (영문/숫자, - _ . : ( ) 와 공백만 사용)"
    done
  fi
  if istrue "$INSTALL_LOGSTASH" && { [[ "$LOGSTASH_PIPELINE_FILE" != /etc/logstash/conf.d/*.conf ]] || [[ "${LOGSTASH_PIPELINE_FILE#/etc/logstash/conf.d/}" == */* ]]; }; then
    die "LOGSTASH_PIPELINE_FILE은 /etc/logstash/conf.d/ 바로 아래의 .conf 파일이어야 합니다. (pipelines.yml이 conf.d/*.conf만 읽습니다): $LOGSTASH_PIPELINE_FILE"
  fi
  if istrue "$INSTALL_NGINX" && [[ "$NGINX_TLS_MODE" == "existing" ]]; then
    [[ -s "$NGINX_TLS_CERT_FILE" && -s "$NGINX_TLS_KEY_FILE" ]] || die "NGINX_TLS_MODE=existing이면 인증서/키 파일이 미리 존재해야 합니다."
  fi
  if [[ "$ES_DISCOVERY_MODE" == "multi-node" ]]; then
    warn "multi-node 선택됨: 이 설치기는 discovery 설정은 생성하지만 노드 간 Transport TLS 인증서 배포/CA 통합은 자동화하지 않습니다. 동일 CA 기반 Transport 인증서를 별도로 구성해야 합니다."
  fi
}


# Preflight for split OS/data storage. Never create a directory on the OS
# filesystem where a network mount was expected.
elk_mount_check() {
  local mp="$ELK_DATA_MOUNT" fs source path dir current_fs probe
  if istrue "${ELK_NETWORK_DRIVE_ENABLED:-false}"; then
    [[ -n "$mp" ]] || die "네트워크 드라이브 사용을 선택했지만 ELK_DATA_MOUNT가 비었습니다."
    [[ -z "$ELK_NETWORK_DRIVE_SIZE_TB" || "$ELK_NETWORK_DRIVE_SIZE_TB" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "ELK_NETWORK_DRIVE_SIZE_TB는 TB 단위 숫자여야 합니다."
  fi
  [[ -n "$mp" ]] || return 0
  validate_abs_path ELK_DATA_MOUNT "$mp"
  [[ "$mp" != "/" ]] || die "ELK_DATA_MOUNT에 / 를 지정할 수 없습니다."
  command -v findmnt >/dev/null 2>&1 || die "NFS/마운트 검증에는 findmnt가 필요합니다."
  if ! findmnt --mountpoint "$mp" >/dev/null 2>&1; then
    local _actual_mounts _nearest _fs _source
    _actual_mounts="$(findmnt -rn -t nfs,nfs4 -o TARGET,SOURCE 2>/dev/null | head -15 || true)"
    _nearest="$(findmnt -n -T "$mp" -o TARGET 2>/dev/null | head -1 || true)"
    _fs="$(findmnt -n -T "$mp" -o FSTYPE 2>/dev/null | head -1 || true)"
    _source="$(findmnt -n -T "$mp" -o SOURCE 2>/dev/null | head -1 || true)"
    die "[NFS 사전 검사 실패] 설정한 네트워크 드라이브 경로를 찾을 수 없습니다.
  ELK_DATA_MOUNT=$mp
  가장 가까운 기존 마운트: ${_nearest:-확인 불가} (${_fs:-알 수 없음} / ${_source:-알 수 없음})
  실제 NFS 마운트 목록:
${_actual_mounts:-  (NFS 마운트 없음)}
  원인: /ELKDAT 와 /ELKDATA 오타, NFS 미마운트, 마운트 경로 불일치.
  확인: findmnt --mountpoint \"$mp\"
  확인: findmnt -t nfs,nfs4
  조치: 실제 마운트 경로와 elk.env의 ELK_DATA_MOUNT를 일치시키세요.
  OS 디스크 오기록 방지를 위해 설치 시작 전에 중단합니다."
  fi
  fs="$(findmnt -n --mountpoint "$mp" -o FSTYPE | head -1)"
  source="$(findmnt -n --mountpoint "$mp" -o SOURCE | head -1)"
  log "데이터 마운트 확인: $mp ($fs / $source)"
  case "$fs" in nfs|nfs4)
    warn "NFS 파일시스템 감지: $mp. Logstash Persistent Queue는 NFS를 지원하지 않습니다."
    ;;
  esac
  for path in "$ES_PATH_DATA" "$LOGSTASH_PATH_DATA" "$PROXYSG_MAIN_SOURCE_DIR" "$PROXYSG_SSL_SOURCE_DIR" "$PROXYSG_MAIN_BACKUP_DIR" "$PROXYSG_SSL_BACKUP_DIR" "$PROXYSG_MAIN_PROCESS_DIR" "$PROXYSG_SSL_PROCESS_DIR"; do
    [[ "$path" == "$mp" || "$path" == "$mp/"* ]] || continue
    case "$path" in "$LOGSTASH_PATH_DATA")
      case "$fs" in nfs|nfs4) die "LOGSTASH_PATH_DATA는 NFS에 배치할 수 없습니다: $path";; esac
    ;; esac
    if [[ "$path" == "$ES_PATH_DATA" ]]; then
      case "$fs" in nfs|nfs4)
        istrue "$ELK_ALLOW_ES_ON_NFS" || die "Elasticsearch 인덱스를 NFS에 배치하려면 성능/잠금/영속성 검증 후 ELK_ALLOW_ES_ON_NFS=true를 명시해야 합니다: $path"
      ;; esac
    fi
  done
  # 네트워크 드라이브를 선택했다면 개별 데이터 경로도 동일한 마운트를 가리켜야 합니다.
  # /ELKDAT 오타는 findmnt -T만으로는 놓칠 수 있으므로 경로 자체를 먼저 검사합니다.
  if istrue "${ELK_NETWORK_DRIVE_ENABLED:-false}"; then
    local _var _value _canonical _check_vars=()
    if istrue "$INSTALL_ELASTICSEARCH"; then _check_vars+=(ES_PATH_DATA); fi
    if istrue "$PROXYSG_FLOW_ENABLED"; then
      _check_vars+=(PROXYSG_MAIN_SOURCE_DIR PROXYSG_SSL_SOURCE_DIR PROXYSG_MAIN_BACKUP_DIR PROXYSG_SSL_BACKUP_DIR PROXYSG_MAIN_PROCESS_DIR PROXYSG_SSL_PROCESS_DIR)
    fi
    if istrue "$SNAPSHOT_REPO_ENABLED"; then _check_vars+=(SNAPSHOT_REPO_PATH); fi
    for _var in "${_check_vars[@]}"; do
      _value="${!_var}"
      validate_abs_path "$_var" "$_value"
      _canonical="$(realpath -m -- "$_value" 2>/dev/null || printf "%s" "$_value")"
      if [[ "$_canonical" != "$mp" && "$_canonical" != "$mp/"* ]]; then
        die "[NFS 경로 불일치] $_var 에 입력한 경로가 설정된 NFS 마운트 밖에 있습니다.
  설정 마운트: ELK_DATA_MOUNT=$mp
  오류 항목: $_var=$_value
  원인 후보: /ELKDAT 와 /ELKDATA 오타, 과거 로컬 경로 사용.
  수정 예시: ES_PATH_DATA=$mp/elk/elasticsearch/data
             PROXYSG_MAIN_SOURCE_DIR=$mp/elk/logs/main
             PROXYSG_SSL_SOURCE_DIR=$mp/elk/logs/ssl
  조치: elk.env에서 오류 항목을 실제 NFS 마운트 하위 경로로 수정하세요.
  설치 서비스 시작 및 OS 디스크 오기록 방지를 위해 즉시 중단합니다."
      fi
    done
    _canonical="$(realpath -m -- "$LOGSTASH_PATH_DATA" 2>/dev/null || printf "%s" "$LOGSTASH_PATH_DATA")"
    if [[ "$_canonical" == "$mp" || "$_canonical" == "$mp/"* ]]; then
      die "[NFS 경로 오류] LOGSTASH_PATH_DATA=$LOGSTASH_PATH_DATA 는 NFS에 저장할 수 없습니다. /var/lib/logstash와 같은 로컬 경로를 사용하세요."
    fi
  fi
  if [[ "$fs" == nfs || "$fs" == nfs4 ]]; then
    # NFS root_squash often denies writes to the mount root, even when the
    # service-specific child directories are correctly writable.
    # Do not write a probe at $mp or loosen its permissions.
    log "NFS mount root 쓰기 테스트 생략(root_squash 지원). 실제 하위 경로/계정 권한은 개별 단계에서 검증합니다."
  fi
}

# Validate an already existing non-local path even if no explicit mount root
# was configured. A missing mount root must never be silently created.
elk_nonlocal_path_guard() {
  local path="$1" role="$2" fs
  [[ -e "$path" ]] || return 0
  fs="$(findmnt -n -T "$path" -o FSTYPE 2>/dev/null | head -1)"
  case "$fs" in
    nfs|nfs4)
      if [[ "$role" == pq ]]; then die "Logstash path.data(PQ)는 NFS에서 지원되지 않습니다: $path"; fi
      if [[ "$role" == es ]] && ! istrue "$ELK_ALLOW_ES_ON_NFS"; then
        die "Elasticsearch 인덱스 NFS 사용은 검증 후 ELK_ALLOW_ES_ON_NFS=true로 명시적으로 허용해야 합니다: $path"
      fi
    ;;
  esac
}

validate_env
elk_mount_check
elk_nonlocal_path_guard "$ES_PATH_DATA" es
elk_nonlocal_path_guard "$LOGSTASH_PATH_DATA" pq
case "$INDEX_MODE" in
  plain) INDEX_MATCH_PATTERN="$INDEX_PREFIX" ;;
  rollover) INDEX_MATCH_PATTERN="${ILM_ROLLOVER_ALIAS}-*" ;;
  daily) INDEX_MATCH_PATTERN="${INDEX_PREFIX}-*" ;;
esac
[[ -n "$INDEX_TEMPLATE_PATTERNS" ]] || INDEX_TEMPLATE_PATTERNS="$INDEX_MATCH_PATTERN"
if istrue "$PROXYSG_FLOW_ENABLED"; then INDEX_MATCH_PATTERN="$INDEX_TEMPLATE_PATTERNS"; fi
[[ -n "$ILM_EXISTING_INDEX_PATTERNS" ]] || ILM_EXISTING_INDEX_PATTERNS="$INDEX_TEMPLATE_PATTERNS"
if [[ "$INDEX_MODE" == "rollover" && -z "$ILM_ROLLOVER_MAX_AGE$ILM_ROLLOVER_MAX_PRIMARY_SHARD_SIZE$ILM_ROLLOVER_MAX_DOCS" ]]; then
  die "INDEX_MODE=rollover에서는 rollover 조건(max_age/max_primary_shard_size/max_docs) 중 하나 이상이 필요합니다."
fi
if ! istrue "$INSTALL_ELASTICSEARCH"; then
  if istrue "$INSTALL_KIBANA" && [[ -z "$KIBANA_ES_HOST" ]]; then die "INSTALL_ELASTICSEARCH=false이면 KIBANA_ES_HOST를 직접 지정해야 합니다."; fi
  if istrue "$INSTALL_LOGSTASH" && [[ -z "$LOGSTASH_ES_HOST" ]]; then die "INSTALL_ELASTICSEARCH=false이면 LOGSTASH_ES_HOST를 직접 지정해야 합니다."; fi
fi
if [[ "$RUN_MODE" == "--validate" || "$RUN_MODE" == "validate" ]]; then
  cat <<VALID
[OK] elk.env 기본 검증 완료
  Elastic major      : $ELASTIC_MAJOR
  Elastic version    : ${ELASTIC_VERSION:-latest}
  Cluster / Node     : $ES_CLUSTER_NAME / $ES_NODE_NAME
  Elasticsearch data: $ES_PATH_DATA
  Index mode         : $INDEX_MODE
  DB storage mode    : $ES_INDEX_MODE
  Index match        : $INDEX_MATCH_PATTERN
  Template patterns  : $INDEX_TEMPLATE_PATTERNS
  Logstash profile   : $LOGSTASH_PROFILE
  ProxySG flow       : $PROXYSG_FLOW_ENABLED
  ILM policy         : $ILM_POLICY_NAME
  Delete age         : $ILM_DELETE_MIN_AGE
  TCP input          : $LS_TCP_ENABLED / $LS_TCP_PORT
  File input         : $LS_FILE_ENABLED / $LS_FILE_PATHS
  FTP server         : $INSTALL_FTP_SERVER / ${FTP_USER}@${FTP_LISTEN_ADDRESS}:${FTP_LISTEN_PORT} -> $FTP_UPLOAD_DIR
  Nginx HTTPS        : $INSTALL_NGINX / ${NGINX_HTTPS_PORT}
  File ingest mgr    : $FILE_INGEST_MANAGER_ENABLED / $FILE_INGEST_SOURCE_DIRS
  Backup compression : $FILE_INGEST_PLAIN_BACKUP_COMPRESSION
  Health monitor     : $HEALTH_MONITOR_ENABLED / $HEALTH_MONITOR_INTERVAL
  Root LVM extend    : $OS_EXTEND_ROOT_LVM
  Swap               : disable=$DISABLE_SWAP create_if_none=$SWAP_CREATE_IF_NONE size_gb=$SWAP_SIZE_GB (0=auto) swappiness=$SYSTEM_SWAPPINESS memory_lock=$ES_BOOTSTRAP_MEMORY_LOCK
  TLS cert days      : ES CA $ES_CA_DAYS / ES server $ES_CERT_DAYS / Nginx $NGINX_TLS_DAYS (ES reissue: $ES_TLS_REISSUE)
  UFW manage         : $UFW_MANAGE (add rules if UFW already active: $UFW_ADD_RULES_IF_ACTIVE)
VALID
  exit 0
fi


# ---- v2.9.4: Ubuntu 설치 때 LVM 볼륨 그룹에 남아 있는 공간을 루트(/)에 모두 할당 ---------------------------
# Ubuntu Server 기본 LVM 설치는 디스크 일부만 루트 LV에 할당합니다. (나머지는 VG의 미할당 공간으로 남음)
# 수동 명령:  sudo lvextend -l +100%FREE -r /dev/mapper/ubuntu--vg-ubuntu--lv
# 안전 규칙: 루트(/)가 일반 LVM 볼륨일 때만 확장하고, LVM이 아니거나 thin 볼륨이거나 남는 공간이 없으면 건너뜁니다.
#            확장이 실패해도 설치는 계속합니다(경고만). 이미 모두 할당된 서버에서 다시 실행해도 아무 일도 하지 않습니다.
extend_root_lvm() {
  local IFS=' '
  local src fstype info vg lv attr free_b size_before size_after
  if ! istrue "${OS_EXTEND_ROOT_LVM:-true}"; then log "루트 디스크 자동 확장: 사용 안 함 (OS_EXTEND_ROOT_LVM=false)"; return 0; fi
  command -v findmnt >/dev/null 2>&1 || { log "루트 디스크 확장 건너뜀: findmnt 명령이 없습니다."; return 0; }
  src="$(findmnt -n -o SOURCE / 2>/dev/null || true)"; fstype="$(findmnt -n -o FSTYPE / 2>/dev/null || true)"
  if [[ -z "$src" || "$src" != /dev/* ]]; then log "루트 디스크 확장 건너뜀: 루트 장치를 확인할 수 없습니다. (${src:-unknown})"; return 0; fi
  if ! command -v lvs >/dev/null 2>&1 || ! command -v vgs >/dev/null 2>&1 || ! command -v lvextend >/dev/null 2>&1; then
    log "루트 디스크 확장 건너뜀: LVM 도구(lvm2)가 없습니다. (LVM 구성이 아닌 서버)"; return 0
  fi
  info="$(lvs --noheadings --separator '|' -o vg_name,lv_name,lv_attr "$src" 2>/dev/null | tr -d ' ' | head -n1 || true)"
  if [[ -z "$info" || "$info" != *"|"*"|"* ]]; then log "루트 디스크 확장 건너뜀: 루트(/)가 LVM 볼륨이 아닙니다. (장치 $src, 파일시스템 ${fstype:-?})"; return 0; fi
  vg="${info%%|*}"; lv="${info#*|}"; attr="${lv#*|}"; lv="${lv%%|*}"
  if [[ "${attr:0:1}" == "V" || "${attr:0:1}" == "t" ]]; then log "루트 디스크 확장 건너뜀: thin 볼륨은 자동 확장 대상이 아닙니다. ($vg/$lv)"; return 0; fi
  free_b="$(vgs --noheadings --units b --nosuffix -o vg_free "$vg" 2>/dev/null | tr -d ' ' | head -n1 || true)"
  if [[ ! "$free_b" =~ ^[0-9]+$ ]]; then warn "루트 디스크 확장 건너뜀: VG 여유 공간을 읽을 수 없습니다. ($vg)"; return 0; fi
  if (( free_b < 4194304 )); then log "루트 디스크 확장 불필요: VG($vg)에 남는 공간이 없습니다. (이미 모두 할당됨)"; return 0; fi
  size_before="$(lvs --noheadings --units g --nosuffix -o lv_size "$src" 2>/dev/null | tr -d ' ' | head -n1 || true)"
  log "루트 LV 확장: $src  (VG $vg 여유 $(( free_b / 1048576 )) MiB 전부 할당, 파일시스템 ${fstype:-?} 함께 확장)"
  if lvextend -l +100%FREE -r "$src"; then
    size_after="$(lvs --noheadings --units g --nosuffix -o lv_size "$src" 2>/dev/null | tr -d ' ' | head -n1 || true)"
    log "루트 LV 확장 완료: ${size_before:-?} GiB → ${size_after:-?} GiB"
  else
    warn "루트 LV 확장에 실패했습니다. 설치는 계속합니다. 직접 실행: sudo lvextend -l +100%FREE -r $src"
  fi
  return 0
}

# ----------------------------- OS -----------------------------
ELK_AUTO_VERSION="2.10.32"
log "ELK Auto Installer v${ELK_AUTO_VERSION}"
log "환경파일: $ENV_FILE"
log "설치 로그: $INSTALL_LOG"

[[ -f /etc/os-release ]] || die "/etc/os-release를 찾을 수 없습니다."
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || warn "Ubuntu가 아닌 OS입니다: ${PRETTY_NAME:-unknown}. 설치는 계속하지만 검증 범위 밖입니다."
log "OS: ${PRETTY_NAME:-unknown}"

extend_root_lvm

if istrue "$SET_HOSTNAME"; then
  log "Hostname 설정: $SYSTEM_HOSTNAME"
  hostnamectl set-hostname "$SYSTEM_HOSTNAME"
fi
if [[ -n "$TIMEZONE" ]]; then
  log "Timezone 설정: $TIMEZONE"
  timedatectl set-timezone "$TIMEZONE"
fi
# NTP activation alone does not guarantee the wall clock is synchronized.
# Wait before HTTPS/APT and Elasticsearch postinst can generate certificates.
ensure_clock_synchronized() {
  local elapsed=0 max_wait=120 synced
  if ! istrue "$ENABLE_NTP"; then
    warn "NTP 자동 동기화 비활성: 서버 UTC 시각을 수동 확인하세요. $(date -u '+%F %T UTC')"
    return 0
  fi
  timedatectl set-ntp true || warn "NTP 활성화 요청 실패: 기존 시간 동기화 서비스 상태를 확인합니다."
  while (( elapsed < max_wait )); do
    synced="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
    if [[ "$synced" == yes ]]; then
      log "NTP 시간 동기화 완료: $(date -u '+%F %T UTC')"
      return 0
    fi
    if (( elapsed % 15 == 0 )); then log "NTP 동기화 대기: ${elapsed}/${max_wait}초 · UTC $(date -u '+%F %T')"; fi
    sleep 3; elapsed=$((elapsed+3))
  done
  timedatectl status >&2 || true
  die "NTP 시간 동기화 미완료: 인증서 생성 전 설치 중단. NTP 서버/UDP 123/VM 호스트 시간을 확인하세요. 폐쇄망은 내부 NTP 또는 정확한 수동 시간 설정 후 ENABLE_NTP=false를 사용하세요."
}
ensure_clock_synchronized

log "커널/메모리 설정 적용"
cat >/etc/sysctl.d/99-elk.conf <<SYSCTL
vm.max_map_count=${VM_MAX_MAP_COUNT}
vm.swappiness=${SYSTEM_SWAPPINESS}
SYSCTL
sysctl --system >/dev/null

# swap 파일: 메모리가 갑자기 모자랄 때 OOM-killer 가 Elasticsearch 를 죽이지 않도록 하는 "안전망" (swappiness 1 이라 평소에는 거의 쓰지 않는다)
ensure_swap() {
  local f="$SWAP_FILE" mem_kb mem_gb size_gb avail_kb need_kb dir
  if swapon --show --noheadings 2>/dev/null | grep -q .; then log "swap 이 이미 켜져 있어 그대로 사용합니다: $(swapon --show --noheadings 2>/dev/null | awk '{printf "%s(%s) ",$1,$3}')"; return 0; fi
  if command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -c -q 2>/dev/null; then warn "컨테이너(LXC/Docker) 안에서는 swap 파일을 만들 수 없어 건너뜁니다."; return 0; fi
  if [[ -e "$f" ]]; then warn "swap 파일 경로에 이미 파일이 있어 덮어쓰지 않습니다: $f"; return 0; fi
  mem_kb="$(awk '/^MemTotal:/{print $2}' /proc/meminfo)"; mem_gb=$(( (mem_kb + 1048575) / 1048576 ))
  size_gb="$SWAP_SIZE_GB"
  if (( size_gb == 0 )); then size_gb=$(( (mem_gb + 1) / 2 )); (( size_gb < 2 )) && size_gb=2; (( size_gb > 8 )) && size_gb=8; fi
  dir="$(dirname "$f")"; mkdir -p "$dir"
  avail_kb="$(df -Pk "$dir" 2>/dev/null | awk 'NR==2{print $4}')"; need_kb=$(( size_gb * 1048576 + 1048576 ))
  if [[ -n "$avail_kb" ]] && (( avail_kb < need_kb )); then warn "swap 파일 공간이 부족해(필요 약 $((size_gb+1))GB, 여유 $((avail_kb/1048576))GB) swap 을 만들지 않습니다: $dir"; return 0; fi
  if ! fallocate -l "${size_gb}G" "$f" 2>/dev/null; then
    dd if=/dev/zero of="$f" bs=1M count=$(( size_gb * 1024 )) status=none 2>/dev/null || { warn "swap 파일을 만들지 못했습니다: $f"; rm -f "$f"; return 0; }
  fi
  chmod 600 "$f"
  if mkswap "$f" >/dev/null 2>&1 && swapon "$f" 2>/dev/null; then
    if [[ -f /etc/fstab ]] && ! grep -qE "^[[:space:]]*${f//\//\\/}[[:space:]]" /etc/fstab; then
      cp -a /etc/fstab "$BACKUP_DIR/fstab.$(date '+%Y%m%d-%H%M%S').bak"
      printf '%s none swap sw 0 0\n' "$f" >>/etc/fstab
    fi
    log "swap 파일 생성·활성화: $f (${size_gb}GB, 메모리 ${mem_gb}GB 기준), vm.swappiness=${SYSTEM_SWAPPINESS}"
  else
    warn "swap 파일을 켜지 못했습니다(파일시스템이 swap 파일을 지원하지 않을 수 있음): $f"; rm -f "$f"
  fi
}
if istrue "$DISABLE_SWAP"; then
  swapoff -a || true
  if [[ -f /etc/fstab ]]; then
    cp -a /etc/fstab "$BACKUP_DIR/fstab.$(date '+%Y%m%d-%H%M%S').bak"
    sed -ri '/^[[:space:]]*[^#].*[[:space:]]swap[[:space:]]/ s/^/# ELK-AUTO disabled swap: /' /etc/fstab
  fi
elif istrue "$SWAP_CREATE_IF_NONE"; then
  ensure_swap
fi

export http_proxy="$HTTP_PROXY" https_proxy="$HTTPS_PROXY" no_proxy="$NO_PROXY"
export HTTP_PROXY="$HTTP_PROXY" HTTPS_PROXY="$HTTPS_PROXY" NO_PROXY="$NO_PROXY"

if [[ -n "$APT_PROXY" ]]; then
  cat >/etc/apt/apt.conf.d/99elk-proxy <<APTCONF
Acquire::http::Proxy "${APT_PROXY}";
Acquire::https::Proxy "${APT_PROXY}";
APTCONF
fi

# >>> ubuntu-component-security (start)
# Canonical USN baseline carried forward from v2.10.32 (2026-12-03).
# Best effort: vulnerable or unverified packages must not block ELK installation.
# Only actual required package/service installation failures remain fatal.
SECURITY_COMPONENT_RESULT="미검증"
SECURITY_COMPONENT_FILE=/etc/elk-auto/component-security.tsv
SECURITY_COMPONENT_PATCH_ERRORS=0

security_component_packages() {
  local phase="$1" action="$2" python_pkg curl_lib source_name pkg state version candidate source_version floor item listing
  local advisory detail severity tmp="" saved=0 warning_count=0 checked_count=0 arch report_error=0 result
  local -A floors=() scope=() targets=() advisories=()
  local -a required=() updates=()
  case "${ID:-}:${VERSION_ID:-}" in
    ubuntu:22.04)
      python_pkg=python3.10; curl_lib=libcurl4
      floors[jq]='1.6-2.1ubuntu3.3'                 # USN-9292-1
      floors[rsync]='3.2.8-0ubuntu0.22.04.1'        # USN-9222-1
      floors[xz-utils]='5.2.5-2ubuntu1.2'           # USN-8945-1
      floors[curl]='7.81.0-1ubuntu1.30'             # USN-8932-1
      floors[python3.10]='3.10.12-1~22.04.18'       # USN-8744-1
      floors[util-linux]='2.37.2-4ubuntu3.6'        # USN-8702-1
      floors[nginx]='1.18.0-6ubuntu14.24'           # USN-9182-1
      ;;
    ubuntu:24.04)
      python_pkg=python3.12; curl_lib=libcurl4t64
      floors[jq]='1.7.1-3ubuntu0.24.04.3'           # USN-9292-1
      floors[rsync]='3.2.8-0ubuntu0.24.04.1'        # USN-9222-1
      floors[xz-utils]='5.6.1+really5.4.5-1ubuntu0.4' # USN-8945-1
      floors[curl]='8.5.0-2ubuntu10.16'             # USN-8932-1
      floors[python3.12]='3.12.3-1ubuntu0.18'       # USN-9293-1
      floors[util-linux]='2.39.3-9ubuntu6.6'        # USN-8702-1
      floors[nginx]='1.24.0-2ubuntu7.21'            # USN-9182-1
      ;;
    *)
      warn "[SECURITY] Ubuntu 22.04/24.04 외 OS: 구성품 CVE 기준 미검증. ELK 설치는 계속합니다."
      SECURITY_COMPONENT_RESULT="지원 OS 외 — CVE 기준 미검증"
      if [[ "$phase" == all ]]; then
        if mkdir -p /etc/elk-auto && tmp="$(mktemp /etc/elk-auto/.component-security.XXXXXX)" && \
           printf '# component-security-v1\t2026-12-03\t%s\tunsupported\n' "${ID:-unknown}:${VERSION_ID:-unknown}" >"$tmp" && \
           chmod 600 "$tmp" && mv -f -- "$tmp" "$SECURITY_COMPONENT_FILE"; then :
        else
          warn "[SECURITY] 미검증 상태 저장 실패"
          [[ -z "$tmp" ]] || rm -f -- "$tmp" || true
        fi
      fi
      return 0
      ;;
  esac
  advisories[jq]=USN-9292-1
  advisories[rsync]=USN-9222-1
  advisories[xz-utils]=USN-8945-1
  advisories[curl]=USN-8932-1
  advisories[python3.10]=USN-8744-1
  advisories[python3.12]=USN-9293-1
  advisories[util-linux]=USN-8702-1
  advisories[nginx]=USN-9182-1
  advisories[vsftpd]=CVE-2026-119567,CVE-2026-119568
  if [[ "$phase" == core || "$phase" == all ]]; then
    for item in jq rsync xz-utils curl "$python_pkg" util-linux; do scope[$item]=1; done
    required+=(jq libjq1 rsync xz-utils liblzma5 curl "$curl_lib" "$python_pkg" "$python_pkg-minimal" "lib$python_pkg-minimal" "lib$python_pkg-stdlib" util-linux mount libmount1 libblkid1)
  fi
  if [[ "$phase" == optional || "$phase" == all ]]; then
    if istrue "$INSTALL_NGINX"; then scope[nginx]=1; required+=(nginx); fi
    if istrue "$INSTALL_FTP_SERVER"; then scope[vsftpd]=1; required+=(vsftpd); fi
  fi
  (( ${#required[@]} > 0 )) || return 0
  for pkg in "${required[@]}"; do targets[$pkg]=1; done
  arch="$(dpkg --print-architecture 2>/dev/null || true)"
  if ! listing="$(dpkg-query -W -f='${binary:Package}\t${source:Package}\t${Status}\n')"; then
    warn "[SECURITY] 설치된 하위 패키지 목록 조회 실패. 확인 가능한 패키지만 검사합니다."
    listing=""; report_error=1
  fi
  while IFS=$'\t' read -r pkg source_name state; do
    [[ -n "$pkg" && -n "$source_name" ]] || continue
    [[ "$state" =~ ^(install|hold)\ ok\ installed$ ]] || continue
    [[ -n "${scope[$source_name]:-}" ]] || continue
    if [[ "$pkg" == *:* && "${pkg#*:}" == "$arch" && -n "${targets[${pkg%%:*}]:-}" ]]; then continue; fi
    targets[$pkg]=1
  done <<<"$listing"
  log "[SECURITY] 구성품 보안 패치 ($phase/$action, Ubuntu $VERSION_ID)"
  if [[ "$action" == patch ]]; then
    for pkg in "${!targets[@]}"; do
      state="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
      version=""
      if [[ "$state" =~ ^(install|hold)\ ok\ installed$ ]]; then
        version="$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)"
      fi
      candidate="$(LC_ALL=C apt-cache policy "$pkg" 2>/dev/null | awk '/^[[:space:]]*Candidate:/ {print $2}' || true)"
      if [[ -z "$candidate" || "$candidate" == '(none)' ]]; then
        warn "[SECURITY] $pkg APT 후보 없음 — 추후 저장소 확인. 설치는 계속합니다."
        continue
      fi
      if [[ "$state" == 'hold ok installed' ]]; then
        if [[ -z "$version" ]] || dpkg --compare-versions "$version" lt "$candidate"; then
          warn "[SECURITY] $pkg hold 상태 — 자동 해제하지 않습니다. 설치=$version 후보=$candidate"
        fi
        continue
      fi
      if [[ -z "$version" ]] || dpkg --compare-versions "$version" lt "$candidate"; then
        updates+=("$pkg")
        log "[SECURITY] 업데이트 대상: $pkg ${version:-미설치} -> $candidate"
      elif dpkg --compare-versions "$version" gt "$candidate"; then
        warn "[SECURITY] $pkg 설치 버전이 APT 후보보다 높습니다: $version > $candidate. 다운그레이드하지 않습니다."
      fi
    done
    if (( ${#updates[@]} > 0 )); then
      if ! apt_install_progress "구성품 보안 패치 ($phase)" --no-remove "${updates[@]}"; then
        SECURITY_COMPONENT_PATCH_ERRORS=$((SECURITY_COMPONENT_PATCH_ERRORS+1))
        warn "[SECURITY] 구성품 추가 보안 업데이트 실패 ($phase). 패키지 상태를 다시 확인하고 ELK 설치를 계속합니다. APT 잠금/hold/저장소/의존성을 추후 점검하세요."
      fi
    else
      log "[SECURITY] 적용 가능한 추가 업데이트 없음"
    fi
    security_component_packages "$phase" verify
    return 0
  fi
  if [[ "$phase" == all ]]; then
    if mkdir -p /etc/elk-auto && tmp="$(mktemp /etc/elk-auto/.component-security.XXXXXX)" && \
       printf '# component-security-v1\t2026-12-03\tubuntu:%s\t%s\n' "$VERSION_ID" "$report_error" >"$tmp"; then
      saved=1
    else
      warn "[SECURITY] 구성품 점검 내역 파일 생성 실패 — 설치는 계속합니다."
      [[ -z "$tmp" ]] || rm -f -- "$tmp" || true
      tmp=""
    fi
  fi
  for pkg in "${!targets[@]}"; do
    state="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
    version="$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)"
    source_name="$(dpkg-query -W -f='${source:Package}' "$pkg" 2>/dev/null || true)"
    source_version="$(dpkg-query -W -f='${source:Version}' "$pkg" 2>/dev/null || true)"
    candidate="$(LC_ALL=C apt-cache policy "$pkg" 2>/dev/null | awk '/^[[:space:]]*Candidate:/ {print $2}' || true)"
    floor="-"; advisory="-"; severity=ok; detail="공지 기준 충족"
    if [[ -n "$source_name" ]]; then
      floor="${floors[$source_name]:--}"; advisory="${advisories[$source_name]:--}"
    fi
    # Only known source versions are compared; no assertion of safety for unknown builds.
    if [[ ! "$state" =~ ^(install|hold)\ ok\ installed$ || -z "$version" ]]; then
      severity=unknown; detail="정상 설치 상태 확인 불가"
    elif [[ -z "$source_name" || -z "$source_version" || -z "${scope[$source_name]:-}" ]]; then
      severity=unknown; detail="소스 패키지/버전 확인 불가"
    elif [[ "$source_name" == vsftpd ]]; then
      severity=pending; detail="Ubuntu CVE 평가 중 (2026-12-03 기준), 수정 버전 미확정"
    elif [[ "$floor" == "-" ]]; then
      severity=unknown; detail="공지 수정 버전 기준 없음"
    elif ! dpkg --compare-versions "$source_version" ge "$floor"; then
      severity=vulnerable; detail="공지 수정 버전 미달"
    fi
    if [[ -z "$candidate" || "$candidate" == '(none)' ]]; then
      [[ "$severity" != ok ]] || severity=unknown
      detail+="; APT 후보 없음"
      candidate="-"
    elif [[ -n "$version" ]] && dpkg --compare-versions "$version" lt "$candidate"; then
      [[ "$severity" != ok ]] || severity=update
      detail+="; APT 업데이트 미적용"
    elif [[ -n "$version" ]] && dpkg --compare-versions "$version" gt "$candidate"; then
      [[ "$severity" != ok ]] || severity=unknown
      detail+="; APT 후보보다 높은 설치본 — 출처 확인 필요"
    fi
    if [[ "$severity" == ok ]]; then
      checked_count=$((checked_count+1))
      log "[SECURITY][PASS] $pkg=$version (소스=$source_version, 공지 최소=$floor, $advisory)"
    else
      warning_count=$((warning_count+1))
      warn "[SECURITY][$severity] $pkg: $detail | 설치=${version:-미확인} | 후보=$candidate | 수정 기준=$floor | $advisory — 설치는 계속합니다."
    fi
    if (( saved )); then
      if ! printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pkg" "${source_name:--}" "${source_version:--}" "$floor" "$advisory" "${version:--}" "$candidate" "$severity" "$detail" >>"$tmp"; then
        saved=0
        warn "[SECURITY] 점검 내역 파일 쓰기 실패"
      fi
    fi
  done
  if [[ "$phase" == all ]]; then
    result="공지 기준 충족 $checked_count개 / 취약·미확인·업데이트 필요 $warning_count개 (2026-12-03 기준)"
    if (( report_error )); then result+=" / 하위 패키지 목록 일부 미확인"; fi
    if (( SECURITY_COMPONENT_PATCH_ERRORS )); then result+=" / 추가 APT 패치 실패 $SECURITY_COMPONENT_PATCH_ERRORS회"; fi
    if (( saved )) && chmod 600 "$tmp" && mv -f -- "$tmp" "$SECURITY_COMPONENT_FILE"; then
      log "[SECURITY] 상세 점검 내역: $SECURITY_COMPONENT_FILE"
    else
      [[ -z "$tmp" ]] || rm -f -- "$tmp" || true
      result+=" / 점검 내역 저장 실패 (설치 로그 확인)"
      warn "[SECURITY] 상세 점검 내역 저장 실패 — 이전 리포트 파일을 최신 결과로 간주하지 마세요."
    fi
    SECURITY_COMPONENT_RESULT="$result"
    log "[SECURITY] 최종 결과: $SECURITY_COMPONENT_RESULT"
    if (( warning_count || report_error || SECURITY_COMPONENT_PATCH_ERRORS || !saved )); then
      warn "[SECURITY] ELK 설치 성공 여부와 별개로 후속 보안 조치가 필요합니다. sudo elk-report --only os --no-html"
    fi
  fi
  return 0
}
# <<< ubuntu-component-security (end)

overall_progress 5 "Ubuntu 기본환경 및 필수 패키지 준비"
log "필수 패키지 설치"
apt_update_safe "Ubuntu/Elastic 저장소 패키지 목록 갱신" || die "APT 목록 갱신 실패"
apt_install_progress "필수 패키지" ca-certificates curl wget gnupg apt-transport-https jq openssl rsync netcat-openbsd lsof unzip xz-utils zstd bzip2 coreutils util-linux logrotate cron python3 || die "필수 패키지 설치 실패"
security_component_packages core patch

# ----------------------------- Elastic APT repo -----------------------------
overall_progress 10 "Elastic ${ELASTIC_MAJOR} APT 저장소 구성"
log "Elastic APT 저장소 구성: ${ELASTIC_MAJOR}"
wget -qO - "$APT_GPG_KEY_URL" | gpg --dearmor --yes -o /usr/share/keyrings/elasticsearch-keyring.gpg
cat >/etc/apt/sources.list.d/elastic-${ELASTIC_MAJOR}.list <<REPO
deb [signed-by=/usr/share/keyrings/elasticsearch-keyring.gpg] ${APT_REPOSITORY_URL}/${ELASTIC_MAJOR}/apt stable main
REPO
apt_update_safe "Ubuntu/Elastic 저장소 패키지 목록 갱신" || die "Elastic APT 목록 갱신 실패"

normalize_elastic_pkg_version() {
  # Debian package versions may include an epoch/revision.
  # Examples: 1:9.5.2-1 -> 9.5.2, 9.5.2 -> 9.5.2
  local v="${1:-}"
  v="${v#*:}"
  v="${v%%-*}"
  printf '%s' "$v"
}

resolve_elastic_pkg_version() {
  # Return the REAL APT package version that corresponds to the requested
  # upstream Elastic version.  Logstash commonly uses an epoch/revision such
  # as 1:9.5.2-1 even when ELASTIC_VERSION is 9.5.2.
  local pkg="$1" requested="$2" resolved=""
  resolved="$(apt-cache madison "$pkg" 2>/dev/null | awk -F'|' -v req="$requested" '
    function trim(s){ gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    {
      v=trim($2)
      n=v
      sub(/^[0-9]+:/, "", n)
      sub(/-.*/, "", n)
      if (n == req) { print v; exit }
    }
  ')"
  if [[ -n "$resolved" ]]; then
    printf '%s\n' "$resolved"
    return 0
  fi
  return 1
}

package_is_installed() {
  local status
  status="$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" || return 1
  [[ "$status" =~ ^(install|hold)\ ok\ installed$ ]]
}
verify_package_installed() {
  local pkg="$1"
  package_is_installed "$pkg" || die "$pkg 패키지 정상 설치 상태 아님: $(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
  log "패키지 설치 검증 완료: $pkg $(dpkg-query -W -f='${Version}' "$pkg")"
}
install_pkg() {
  local pkg="$1" installed="" resolved="" installed_upstream=""
  if package_is_installed "$pkg"; then
    installed="$(dpkg-query -W -f='${Version}' "$pkg")"
  else
    log "$pkg 미설치/불완전 설치 상태 — APT 설치 진행"
  fi

  if [[ -n "$ELASTIC_VERSION" ]]; then
    resolved="$(resolve_elastic_pkg_version "$pkg" "$ELASTIC_VERSION" || true)"
    if [[ -z "$resolved" ]]; then
      echo "[$(_ts)] [ERROR] $pkg의 요청 버전 ${ELASTIC_VERSION}에 대응하는 APT 패키지 버전을 찾지 못했습니다." >&2
      echo "[INFO] ${pkg} 저장소에서 확인되는 버전:" >&2
      apt-cache madison "$pkg" 2>/dev/null | head -20 >&2 || true
      return 100
    fi

    log "$pkg 버전 확인: 요청=${ELASTIC_VERSION} / APT=${resolved}"

    if [[ -n "$installed" ]]; then
      installed_upstream="$(normalize_elastic_pkg_version "$installed")"
      if [[ "$installed_upstream" == "$ELASTIC_VERSION" ]]; then
        log "$pkg 이미 설치됨: $installed (upstream ${ELASTIC_VERSION})"
        return 0
      fi
      log "$pkg 설치 버전 변경: 현재=$installed / 요청=${ELASTIC_VERSION} / APT=$resolved"
    else
      log "$pkg upstream ${ELASTIC_VERSION} -> APT version ${resolved} 로 설치"
    fi

    # Never downgrade an existing Elastic Stack component during OneClick
    # reconciliation. Upgrade/downgrade requires an explicit stack operation.
    if [[ -n "$installed" ]] && dpkg --compare-versions "$installed" gt "$resolved"; then
      log "[WARN] $pkg 다운그레이드 방지: 설치=$installed / elk.env 요청=$resolved. 현재 설치 버전을 유지합니다."
      return 0
    fi

    # IMPORTANT: apt-get receives the exact Debian package version returned by
    # apt-cache madison, not the upstream-only version.
    apt_install_progress "$pkg ${ELASTIC_VERSION}" "${pkg}=${resolved}" || die "$pkg APT 설치 실패"
    verify_package_installed "$pkg"
  else
    if [[ -n "$installed" ]]; then
      log "$pkg 이미 설치됨: $installed"
      return 0
    fi
    log "$pkg 최신 ${ELASTIC_MAJOR} 설치"
    apt_install_progress "$pkg ${ELASTIC_MAJOR}" "$pkg" || die "$pkg APT 설치 실패"
    verify_package_installed "$pkg"
  fi
}

if istrue "$INSTALL_ELASTICSEARCH"; then overall_progress 15 "Elasticsearch 패키지 다운로드/설치"; install_pkg elasticsearch; fi
if istrue "$INSTALL_KIBANA"; then overall_progress 28 "Kibana 패키지 다운로드/설치"; install_pkg kibana; fi
if istrue "$INSTALL_LOGSTASH"; then overall_progress 38 "Logstash 패키지 다운로드/설치"; install_pkg logstash; fi
if istrue "$INSTALL_NGINX"; then overall_progress 45 "Nginx 패키지 설치"; log "Nginx 설치"; apt_install_progress "Nginx" nginx || die "Nginx 패키지 설치 실패"; fi
if istrue "$INSTALL_FTP_SERVER"; then
  overall_progress 48 "FTP(vsftpd) 패키지 설치"
  log "FTP 서버 패키지 설치: $FTP_PACKAGE"
  apt_install_progress "FTP 서버" "$FTP_PACKAGE" || die "FTP 서버 패키지 설치 실패"
fi
security_component_packages optional patch

# ----------------------------- FTP server -----------------------------
overall_progress 50 "FTP 계정/경로 및 vsftpd 설정"
if istrue "$INSTALL_FTP_SERVER"; then
  # 그룹/계정 생성. 기본 shell은 nologin이며 PAM pam_shells 호환을 위해 /etc/shells에 등록합니다.
  getent group "$FTP_GROUP" >/dev/null || groupadd --system "$FTP_GROUP"
  if [[ "$FTP_USER_SHELL" == */nologin && -x "$FTP_USER_SHELL" ]] && ! grep -qxF "$FTP_USER_SHELL" /etc/shells 2>/dev/null; then
    echo "$FTP_USER_SHELL" >> /etc/shells
  fi
  if ! id "$FTP_USER" >/dev/null 2>&1; then
    useradd --create-home --home-dir "$FTP_ROOT_DIR" --gid "$FTP_GROUP" --shell "$FTP_USER_SHELL" "$FTP_USER"
    log "FTP 전용 계정 생성: $FTP_USER"
  else
    usermod -d "$FTP_ROOT_DIR" -g "$FTP_GROUP" -s "$FTP_USER_SHELL" "$FTP_USER"
  fi
  if [[ -z "$FTP_PASSWORD" ]]; then
    SAVED_FTP="$(load_saved_secret FTP_PASSWORD 2>/dev/null || true)"
    FTP_PASSWORD="${SAVED_FTP:-$(random_secret)}"
  fi
  printf '%s:%s\n' "$FTP_USER" "$FTP_PASSWORD" | chpasswd
  save_secret FTP_USER "$FTP_USER"
  save_secret FTP_PASSWORD "$FTP_PASSWORD"

  # chroot root는 사용자 쓰기 금지, upload 폴더만 쓰기 허용.
  mkdir -p "$FTP_ROOT_DIR" "$FTP_UPLOAD_DIR" "$(dirname "$FTP_LOG_FILE")"
  chown root:root "$FTP_ROOT_DIR"
  chmod "$FTP_ROOT_MODE" "$FTP_ROOT_DIR"
  chown "$FTP_USER:$FTP_GROUP" "$FTP_UPLOAD_DIR"
  chmod "$FTP_UPLOAD_MODE" "$FTP_UPLOAD_DIR"

  # 지정한 업로드 디렉터리가 깊은 경로인 경우 중간 경로는 접근 가능하게 유지.
  cur="$(dirname "$FTP_UPLOAD_DIR")"
  while [[ "$cur" != "$FTP_ROOT_DIR" && "$cur" != "/" ]]; do
    chmod o+x "$cur" 2>/dev/null || true
    cur="$(dirname "$cur")"
  done

  FTP_TLS_CN_EFFECTIVE="${FTP_TLS_CN:-$(hostname -f 2>/dev/null || hostname)}"
  if istrue "$FTP_TLS_ENABLED"; then
    if [[ ! -s "$FTP_TLS_CERT_FILE" || ! -s "$FTP_TLS_KEY_FILE" ]]; then
      log "FTP TLS self-signed 인증서 생성: CN=$FTP_TLS_CN_EFFECTIVE"
      mkdir -p "$(dirname "$FTP_TLS_CERT_FILE")" "$(dirname "$FTP_TLS_KEY_FILE")"
      openssl req -x509 -nodes -newkey rsa:3072 -sha256 -days "$FTP_TLS_DAYS" \
        -subj "/CN=${FTP_TLS_CN_EFFECTIVE}" \
        -keyout "$FTP_TLS_KEY_FILE" -out "$FTP_TLS_CERT_FILE" >/dev/null 2>&1
    fi
    chmod 600 "$FTP_TLS_KEY_FILE"
    chmod 644 "$FTP_TLS_CERT_FILE"
  fi

  backup_file /etc/vsftpd.conf
  cat >/etc/vsftpd.conf <<EOF_FTP
listen=YES
listen_ipv6=NO
listen_address=${FTP_LISTEN_ADDRESS}
listen_port=${FTP_LISTEN_PORT}
anonymous_enable=$(istrue "$FTP_ALLOW_ANONYMOUS" && echo YES || echo NO)
local_enable=YES
write_enable=YES
download_enable=$(istrue "$FTP_DOWNLOAD_ENABLE" && echo YES || echo NO)
local_umask=${FTP_LOCAL_UMASK}
local_root=${FTP_ROOT_DIR}
chroot_local_user=$(istrue "$FTP_CHROOT_LOCAL_USER" && echo YES || echo NO)
allow_writeable_chroot=$(istrue "$FTP_ALLOW_WRITEABLE_CHROOT" && echo YES || echo NO)
userlist_enable=YES
userlist_deny=NO
userlist_file=/etc/vsftpd.user_list
pam_service_name=vsftpd
dirmessage_enable=YES
use_localtime=YES
xferlog_enable=YES
log_ftp_protocol=YES
vsftpd_log_file=${FTP_LOG_FILE}
ftpd_banner=${FTP_BANNER}
pasv_enable=$(istrue "$FTP_PASV_ENABLE" && echo YES || echo NO)
pasv_min_port=${FTP_PASV_MIN_PORT}
pasv_max_port=${FTP_PASV_MAX_PORT}
port_enable=$(istrue "$FTP_ACTIVE_ENABLE" && echo YES || echo NO)
connect_from_port_20=$(istrue "$FTP_CONNECT_FROM_PORT_20" && echo YES || echo NO)
max_clients=${FTP_MAX_CLIENTS}
max_per_ip=${FTP_MAX_PER_IP}
idle_session_timeout=${FTP_IDLE_SESSION_TIMEOUT}
data_connection_timeout=${FTP_DATA_CONNECTION_TIMEOUT}
ssl_enable=$(istrue "$FTP_TLS_ENABLED" && echo YES || echo NO)
EOF_FTP
  if [[ -n "$FTP_PASV_ADDRESS" ]]; then echo "pasv_address=${FTP_PASV_ADDRESS}" >>/etc/vsftpd.conf; fi
  if istrue "$FTP_TLS_ENABLED"; then
    cat >>/etc/vsftpd.conf <<EOF_FTP_TLS
rsa_cert_file=${FTP_TLS_CERT_FILE}
rsa_private_key_file=${FTP_TLS_KEY_FILE}
force_local_logins_ssl=$(istrue "$FTP_TLS_FORCE" && echo YES || echo NO)
force_local_data_ssl=$(istrue "$FTP_TLS_FORCE" && echo YES || echo NO)
require_ssl_reuse=$(istrue "$FTP_TLS_REQUIRE_REUSE" && echo YES || echo NO)
ssl_sslv2=NO
ssl_sslv3=NO
EOF_FTP_TLS
  fi
  printf '%s\n' "$FTP_USER" >/etc/vsftpd.user_list
  chmod 600 /etc/vsftpd.user_list
  log "FTP 구성 완료: ${FTP_USER}@${FTP_LISTEN_ADDRESS}:${FTP_LISTEN_PORT}, upload=${FTP_UPLOAD_DIR}"
fi

# ----------------------------- ProxySG MAIN/SSL directories -----------------------------
overall_progress 54 "ProxySG 로그 디렉터리 및 권한 설정"
if istrue "$PROXYSG_FLOW_ENABLED"; then
  log "ProxySG 로그 처리 디렉터리 생성"
  _ps_src=("$PROXYSG_MAIN_SOURCE_DIR" "$PROXYSG_SSL_SOURCE_DIR")
  _ps_bak=("$PROXYSG_MAIN_BACKUP_DIR" "$PROXYSG_SSL_BACKUP_DIR")
  _ps_prc=("$PROXYSG_MAIN_PROCESS_DIR" "$PROXYSG_SSL_PROCESS_DIR")
  if istrue "$PROXYSG_CLOUD_ENABLED"; then
    _ps_src+=("$PROXYSG_CLOUD_SOURCE_DIR"); _ps_bak+=("$PROXYSG_CLOUD_BACKUP_DIR"); _ps_prc+=("$PROXYSG_CLOUD_PROCESS_DIR")
  fi
  # NFS root_squash: never recursively chown/chmod a pre-provisioned share.
  # Requiring real user permissions avoids damage to existing NFS ownership.
  for _dir in "${_ps_src[@]}" "${_ps_bak[@]}" "${_ps_prc[@]}"; do
    _fstype="$(findmnt -n -T "$_dir" -o FSTYPE 2>/dev/null | head -1 || true)"
    if [[ "$_fstype" == nfs || "$_fstype" == nfs4 ]]; then
      [[ -d "$_dir" ]] || die "NFS 경로를 서버에서 먼저 생성하고 UID/GID를 지정하세요: $_dir"
    else
      mkdir -p "$_dir"
    fi
  done
  for _dir in "${_ps_src[@]}" "${_ps_bak[@]}"; do
    _fstype="$(findmnt -n -T "$_dir" -o FSTYPE 2>/dev/null | head -1 || true)"
    if [[ "$_fstype" == nfs || "$_fstype" == nfs4 ]]; then
      runuser -u "$FTP_USER" -- test -w "$_dir" || die "NFS FTP 계정 쓰기 불가: $FTP_USER -> $_dir (NFS 서버 UID/GID/ACL 확인)"
    else
      chown -R "$FTP_USER:$FTP_GROUP" "$_dir"
      chmod "$PROXYSG_DIR_MODE" "$_dir"
    fi
  done
  for _dir in "${_ps_prc[@]}"; do
    _fstype="$(findmnt -n -T "$_dir" -o FSTYPE 2>/dev/null | head -1 || true)"
    if [[ "$_fstype" == nfs || "$_fstype" == nfs4 ]]; then
      runuser -u logstash -- test -w "$_dir" || die "NFS Logstash 계정 쓰기 불가: $_dir (NFS 서버 UID/GID/ACL 확인)"
    else
      chown -R logstash:logstash "$_dir"
      chmod "$PROXYSG_DIR_MODE" "$_dir"
    fi
  done
fi

# ----------------------------- Elasticsearch bootstrap -----------------------------
overall_progress 58 "Elasticsearch 설정 및 Security/TLS 초기화"
if istrue "$INSTALL_ELASTICSEARCH"; then
  if istrue "$ES_BOOTSTRAP_MEMORY_LOCK" && command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -c -q 2>/dev/null; then
    warn "컨테이너(LXC/Docker) 안에서는 memory lock 이 막혀 Elasticsearch 가 시작하지 못할 수 있어 ES_BOOTSTRAP_MEMORY_LOCK 을 false 로 바꿔 진행합니다."
    ES_BOOTSTRAP_MEMORY_LOCK=false
  fi
  mkdir -p /etc/systemd/system/elasticsearch.service.d
  cat >/etc/systemd/system/elasticsearch.service.d/override.conf <<EOF_ES_SYSTEMD
[Service]
LimitNOFILE=${ES_LIMIT_NOFILE}
LimitNPROC=${ES_LIMIT_NPROC}
EOF_ES_SYSTEMD
  if istrue "$ES_BOOTSTRAP_MEMORY_LOCK"; then
    echo 'LimitMEMLOCK=infinity' >>/etc/systemd/system/elasticsearch.service.d/override.conf
  fi
  # Ensure the data mount exists before Elasticsearch is ever started.
  if [[ -n "$ELK_DATA_MOUNT" && ( "$ES_PATH_DATA" == "$ELK_DATA_MOUNT" || "$ES_PATH_DATA" == "$ELK_DATA_MOUNT/"* ) ]]; then
    mkdir -p /etc/systemd/system/elasticsearch.service.d
    cat >/etc/systemd/system/elasticsearch.service.d/elk-data-mount.conf <<EOF_ES_MOUNT
[Unit]
RequiresMountsFor=$ELK_DATA_MOUNT
AssertPathIsMountPoint=$ELK_DATA_MOUNT
EOF_ES_MOUNT
  fi
  systemctl daemon-reload

  ensure_clock_synchronized
  # 최초 부팅 시 Elastic의 자동 보안 설정/TLS 인증서 생성을 이용
  if [[ ! -f "$ES_CA" && ! -f /etc/elasticsearch/certs/http.p12 ]]; then
    log "Elasticsearch 최초 시작 - 자동 보안/TLS 생성"
    systemctl enable elasticsearch >/dev/null 2>&1 || true
    systemctl start elasticsearch
    if ! wait_for_http_code "https://127.0.0.1:9200" "$ES_CA" '200|401'; then
      journalctl -u elasticsearch -n 120 --no-pager || true
      es_tls_diagnostics
      die "Elasticsearch 최초 시작 확인 실패 — 서버 시간/TLS 유효기간과 서비스 로그 확인"
    fi
  else
    log "기존 Elasticsearch TLS 구성 감지"
    systemctl start elasticsearch || true
    wait_for_http_code "https://127.0.0.1:9200" "$ES_CA" '200|401' || true
  fi

  detect_es_local_url || true
  log "현재 Elasticsearch 로컬 URL 감지: $ES_LOCAL_URL"

  # 보안이 켜져 있을 때 관리자 비밀번호 확보
  if istrue "$ES_SECURITY_ENABLED"; then
    [[ -f "$ES_CA" ]] || die "Elasticsearch CA 인증서를 찾을 수 없습니다: $ES_CA"
    require_es_auth_transport

    # 사용자가 Wizard에서 지정한 목표 비밀번호는 운영 설정 재시작 뒤 복구 과정에서도 유지한다.
    DESIRED_ELASTIC_PASSWORD="$ELASTIC_PASSWORD"
    CURRENT_PW=""
    if [[ -n "$ELASTIC_PASSWORD" ]] && es_auth_ok "$ELASTIC_PASSWORD"; then
      CURRENT_PW="$ELASTIC_PASSWORD"
      log "환경파일의 elastic 비밀번호 확인 완료"
    else
      SAVED_ELASTIC="$(load_saved_secret ELASTIC_PASSWORD 2>/dev/null || true)"
      if [[ -n "$SAVED_ELASTIC" ]] && es_auth_ok "$SAVED_ELASTIC"; then
        CURRENT_PW="$SAVED_ELASTIC"
        log "저장된 elastic 비밀번호 확인 완료"
      fi
    fi

    if [[ -z "$CURRENT_PW" ]]; then
      log "elastic 관리자 비밀번호 재설정(자동 생성)"
      require_es_auth_transport
      RESET_OUT="$(/usr/share/elasticsearch/bin/elasticsearch-reset-password -u "$ELASTIC_USERNAME" -b -s 2>&1)" || die "elastic 비밀번호 자동 재설정 명령 실패 (출력은 비밀번호 보호를 위해 생략)"
      # -s 모드는 보통 값만 출력. 형식이 달라도 마지막 비어있지 않은 줄을 사용.
      CURRENT_PW="$(printf '%s\n' "$RESET_OUT" | awk 'NF{line=$0} END{print line}' | sed -E 's/^New value: //')"
      [[ -n "$CURRENT_PW" ]] || die "elastic 비밀번호 자동 재설정 결과가 비어 있습니다."
      save_secret ELASTIC_PASSWORD "$CURRENT_PW"
      unset RESET_OUT
      if ! es_auth_ok "$CURRENT_PW"; then
        die "재설정된 elastic 비밀번호 인증 실패 (HTTP 401). 비밀번호는 보호된 secrets.env에 저장했습니다."
      fi
    fi

    if [[ -n "$ELASTIC_PASSWORD" && "$CURRENT_PW" != "$ELASTIC_PASSWORD" ]]; then
      log "사용자 지정 ELASTIC_PASSWORD 적용"
      pw_json="$(jq -n --arg p "$ELASTIC_PASSWORD" '{password:$p}')"
      resp="$(es_curl POST "/_security/user/${ELASTIC_USERNAME}/_password" "$pw_json" "$CURRENT_PW")"
      if [[ "$(echo "$resp" | jq -r '.error.type? // empty')" != "" ]]; then
        die "ELASTIC_PASSWORD 변경 실패: $resp"
      fi
      CURRENT_PW="$ELASTIC_PASSWORD"
    fi
    ELASTIC_PASSWORD="$CURRENT_PW"
    save_secret ELASTIC_PASSWORD "$ELASTIC_PASSWORD"
  fi

  log "Elasticsearch 서비스 중지 후 운영 설정 적용"
  systemctl stop elasticsearch || true

  # v2.9.4: 자동 생성된 인증서(CA 약 3년, 서버 약 2년)를 설정한 기간(기본 20년)으로 다시 발급한다. 같은 CA 키를 쓰므로 CA 를 믿는 곳은 그대로 동작한다.
  ES_TLS_PEM=false
  if istrue "$ES_SECURITY_ENABLED" && istrue "$ES_HTTP_TLS_ENABLED" && istrue "$ES_TLS_REISSUE"; then
    if [[ -f "$SCRIPT_DIR/elk-tls-lib.sh" ]]; then
      # shellcheck disable=SC1091
      source "$SCRIPT_DIR/elk-tls-lib.sh"
      export TLS_CERT_DIR=/etc/elasticsearch/certs TLS_CA_DAYS="$ES_CA_DAYS" TLS_CERT_DAYS="$ES_CERT_DAYS" TLS_EXTRA_SANS="$ES_CERT_EXTRA_SANS" TLS_NEW_CA_OK=1 TLS_ES_GROUP=elasticsearch
      _need=1
      if [[ -s /etc/elasticsearch/certs/pem/http.crt && -s /etc/elasticsearch/certs/pem/ca.crt ]]; then
        _l_cert="$(tls_days_left /etc/elasticsearch/certs/pem/http.crt 2>/dev/null || echo 0)"; _l_ca="$(tls_days_left /etc/elasticsearch/certs/pem/ca.crt 2>/dev/null || echo 0)"
        if (( _l_cert >= ES_CERT_DAYS - 30 && _l_ca >= ES_CA_DAYS - 30 )) && tls_verify_es_set 2>/dev/null; then _need=0; log "Elasticsearch 인증서가 이미 충분히 깁니다(서버 ${_l_cert}일 / CA ${_l_ca}일 남음). 그대로 사용합니다."; ES_TLS_PEM=true; fi
      fi
      if (( _need )); then
        if tls_es_reissue && tls_verify_es_set; then
          ES_TLS_PEM=true
          log "Elasticsearch 인증서 발급 완료 (방식 $TLS_RESULT_MODE): CA ${ES_CA_DAYS}일 / 서버 ${ES_CERT_DAYS}일 — /etc/elasticsearch/certs/pem"
        else
          warn "Elasticsearch 인증서를 다시 발급하지 못해 자동 생성된 기본 인증서를 그대로 사용합니다: ${TLS_ERR:-알 수 없는 오류}"
        fi
      fi
    else
      warn "elk-tls-lib.sh 가 없어 Elasticsearch 인증서를 다시 발급하지 않습니다. (자동 생성된 기본 인증서 사용)"
    fi
  fi

  # Recheck after the service stop: network storage must not disappear during TLS setup.
  elk_mount_check

  # path.data 변경 시 최초 데이터(보안 인덱스 포함) 안전 복사
  if [[ "$ES_PATH_DATA" != "/var/lib/elasticsearch" ]]; then
    _es_fs="$(findmnt -n -T "$ES_PATH_DATA" -o FSTYPE 2>/dev/null | head -1 || true)"
    if [[ "$_es_fs" == nfs || "$_es_fs" == nfs4 ]]; then
      [[ -d "$ES_PATH_DATA" ]] || die "NFS Elasticsearch 데이터 경로를 서버에서 먼저 생성하세요: $ES_PATH_DATA"
      runuser -u elasticsearch -- test -w "$ES_PATH_DATA" || die "Elasticsearch NFS 쓰기 권한 없음: $ES_PATH_DATA (UID/GID 확인)"
    else
      mkdir -p "$ES_PATH_DATA"
      chown elasticsearch:elasticsearch "$ES_PATH_DATA"
      chmod 750 "$ES_PATH_DATA"
    fi
    src_count="$(find /var/lib/elasticsearch -mindepth 1 -maxdepth 1 2>/dev/null | wc -l || true)"
    dst_count="$(find "$ES_PATH_DATA" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l || true)"
    if (( src_count > 0 && dst_count == 0 )); then
      log "기본 Elasticsearch 데이터를 새 경로로 복사: $ES_PATH_DATA"
      if [[ "$_es_fs" == nfs || "$_es_fs" == nfs4 ]]; then
        # NFS root_squash forbids root ownership and ACL preservation.
        # Copy as the owning service account; keep its source metadata on disk.
        runuser -u elasticsearch -- rsync -r --no-owner --no-group --no-perms --no-times           /var/lib/elasticsearch/ "$ES_PATH_DATA/"
        _es_diff="$(runuser -u elasticsearch -- rsync -rcn --no-owner --no-group --no-perms --no-times           /var/lib/elasticsearch/ "$ES_PATH_DATA/" || true)"
        [[ -z "$_es_diff" ]] || die "NFS Elasticsearch 데이터 복사 검증 실패: $_es_diff"
      else
        rsync -aHAX /var/lib/elasticsearch/ "$ES_PATH_DATA/"
        chown -R elasticsearch:elasticsearch "$ES_PATH_DATA"
      fi
    elif (( src_count > 0 && dst_count > 0 )); then
      die "기본 경로와 새 데이터 경로에 모두 데이터가 있습니다. 자동 전환하면 기존 인덱스가 누락될 수 있어 중단합니다. 수동으로 데이터 복사/검증 후 전환하세요."
    fi
  fi
  mkdir -p "$ES_PATH_LOGS"
  chown -R elasticsearch:elasticsearch "$ES_PATH_LOGS"

  if istrue "$SNAPSHOT_REPO_ENABLED"; then
    _snapshot_fs="$(findmnt -n -T "$SNAPSHOT_REPO_PATH" -o FSTYPE 2>/dev/null | head -1 || true)"
    if [[ "$_snapshot_fs" == nfs || "$_snapshot_fs" == nfs4 ]]; then
      [[ -d "$SNAPSHOT_REPO_PATH" ]] || die "Snapshot NFS 디렉터리를 서버에서 먼저 생성하세요: $SNAPSHOT_REPO_PATH"
      runuser -u elasticsearch -- test -w "$SNAPSHOT_REPO_PATH" || die "Snapshot NFS 권한 오류(elasticsearch): $SNAPSHOT_REPO_PATH"
    else
      mkdir -p "$SNAPSHOT_REPO_PATH"
      chown -R elasticsearch:elasticsearch "$SNAPSHOT_REPO_PATH"
      chmod 750 "$SNAPSHOT_REPO_PATH"
    fi
  fi

  backup_file /etc/elasticsearch/elasticsearch.yml
  {
    echo "# Managed by ELK Auto Installer"
    echo "cluster.name: \"${ES_CLUSTER_NAME}\""
    echo "node.name: \"${ES_NODE_NAME}\""
    echo "path.data: \"${ES_PATH_DATA}\""
    echo "path.logs: \"${ES_PATH_LOGS}\""
    echo "network.host: \"${ES_NETWORK_HOST}\""
    echo "http.port: ${ES_HTTP_PORT}"
    echo "transport.port: ${ES_TRANSPORT_PORT}"
    echo "action.destructive_requires_name: ${ES_ACTION_DESTRUCTIVE_REQUIRES_NAME}"
    echo "bootstrap.memory_lock: ${ES_BOOTSTRAP_MEMORY_LOCK}"
    if [[ "$ES_DISCOVERY_MODE" == "single-node" ]]; then
      echo "discovery.type: single-node"
    else
      [[ -n "$ES_DISCOVERY_SEED_HOSTS" ]] && echo "discovery.seed_hosts: $(csv_to_json_array "$ES_DISCOVERY_SEED_HOSTS")"
      [[ -n "$ES_CLUSTER_INITIAL_MASTER_NODES" ]] && echo "cluster.initial_master_nodes: $(csv_to_json_array "$ES_CLUSTER_INITIAL_MASTER_NODES")"
    fi
    echo "xpack.security.enabled: ${ES_SECURITY_ENABLED}"
    if istrue "$ES_SECURITY_ENABLED"; then
      echo "xpack.security.enrollment.enabled: ${ES_ENROLLMENT_ENABLED}"
      echo "xpack.security.http.ssl.enabled: ${ES_HTTP_TLS_ENABLED}"
      if istrue "$ES_HTTP_TLS_ENABLED"; then
        if [[ "$ES_TLS_PEM" == true ]]; then tls_yml_pem_lines true false; else echo "xpack.security.http.ssl.keystore.path: certs/http.p12"; fi
      fi
      echo "xpack.security.transport.ssl.enabled: ${ES_TRANSPORT_TLS_ENABLED}"
      if istrue "$ES_TRANSPORT_TLS_ENABLED"; then
        echo "xpack.security.transport.ssl.verification_mode: certificate"
        if [[ "$ES_TLS_PEM" == true ]]; then tls_yml_pem_lines false true; else
          echo "xpack.security.transport.ssl.keystore.path: certs/transport.p12"
          echo "xpack.security.transport.ssl.truststore.path: certs/transport.p12"
        fi
      fi
    fi
    [[ -n "$ES_DISK_WATERMARK_LOW" ]] && echo "cluster.routing.allocation.disk.watermark.low: \"${ES_DISK_WATERMARK_LOW}\""
    [[ -n "$ES_DISK_WATERMARK_HIGH" ]] && echo "cluster.routing.allocation.disk.watermark.high: \"${ES_DISK_WATERMARK_HIGH}\""
    [[ -n "$ES_DISK_WATERMARK_FLOOD_STAGE" ]] && echo "cluster.routing.allocation.disk.watermark.flood_stage: \"${ES_DISK_WATERMARK_FLOOD_STAGE}\""
    [[ -n "$ES_CLUSTER_INFO_UPDATE_INTERVAL" ]] && echo "cluster.info.update.interval: \"${ES_CLUSTER_INFO_UPDATE_INTERVAL}\""
    if istrue "$SNAPSHOT_REPO_ENABLED"; then
      echo "path.repo: [\"${SNAPSHOT_REPO_PATH}\"]"
    fi
    if [[ -n "$ES_EXTRA_CONFIG_FILE" ]]; then
      [[ -f "$ES_EXTRA_CONFIG_FILE" ]] || die "ES_EXTRA_CONFIG_FILE 없음: $ES_EXTRA_CONFIG_FILE"
      echo
      echo "# ---- user extra config ----"
      cat "$ES_EXTRA_CONFIG_FILE"
    fi
  } >/etc/elasticsearch/elasticsearch.yml
  chown root:elasticsearch /etc/elasticsearch/elasticsearch.yml
  chmod 660 /etc/elasticsearch/elasticsearch.yml

  mkdir -p /etc/elasticsearch/jvm.options.d
  if [[ "$ES_HEAP_MODE" == "fixed" ]]; then
    cat >/etc/elasticsearch/jvm.options.d/99-heap.options <<EOF_HEAP
-Xms${ES_HEAP_MIN}
-Xmx${ES_HEAP_MAX}
EOF_HEAP
  else
    rm -f /etc/elasticsearch/jvm.options.d/99-heap.options
  fi

  log "Elasticsearch 운영 설정으로 시작"
  systemctl start elasticsearch
  if istrue "$ES_SECURITY_ENABLED" && istrue "$ES_HTTP_TLS_ENABLED"; then
    ES_LOCAL_URL="https://127.0.0.1:${ES_HTTP_PORT}"
  else
    ES_LOCAL_URL="http://127.0.0.1:${ES_HTTP_PORT}"
  fi
  if [[ -z "$KIBANA_ES_HOST" ]]; then KIBANA_ES_HOST="$ES_LOCAL_URL"; fi
  if [[ -z "$LOGSTASH_ES_HOST" ]]; then LOGSTASH_ES_HOST="$ES_LOCAL_URL"; fi
  if ! wait_for_http_code "$ES_LOCAL_URL" "$ES_CA" '200|401'; then
    journalctl -u elasticsearch -n 160 --no-pager || true
    es_tls_diagnostics
    die "Elasticsearch 시작 실패 — 서버 시간/TLS 유효기간과 서비스 로그 확인"
  fi

  # 보안 false면 URL 재정의 후 확인
  if ! istrue "$ES_SECURITY_ENABLED"; then
    ELASTIC_PASSWORD=""
    ES_LOCAL_URL="http://127.0.0.1:${ES_HTTP_PORT}"
  elif ! wait_for_es_auth "$ELASTIC_PASSWORD" 60; then
    warn "운영 설정 적용 직후 elastic 인증이 아직 준비되지 않았거나 기존 비밀번호가 유효하지 않습니다. 마지막 HTTP=${ES_AUTH_LAST_CODE:-unknown}"
    warn "보안 인덱스 복구 지연/재시작 타이밍에 대비해 elastic 비밀번호를 안전하게 다시 동기화합니다."

    require_es_auth_transport
    [[ "${ES_AUTH_LAST_CODE:-}" == 401 ]] || die "elastic 인증 실패가 HTTP 401이 아닙니다. 비밀번호 재설정하지 않습니다."
    RESET_OUT="$(/usr/share/elasticsearch/bin/elasticsearch-reset-password -u "$ELASTIC_USERNAME" -b -s 2>&1)" || die "운영 설정 후 elastic 비밀번호 복구 명령 실패 (출력 생략)"
    RECOVERY_PW="$(printf '%s\n' "$RESET_OUT" | awk 'NF{line=$0} END{print line}' | sed -E 's/^New value: //')"
    [[ -n "$RECOVERY_PW" ]] || die "운영 설정 적용 후 elastic 비밀번호 복구 결과가 비어 있습니다."
    save_secret ELASTIC_PASSWORD "$RECOVERY_PW"
    unset RESET_OUT

    if ! wait_for_es_auth "$RECOVERY_PW" 90; then
      journalctl -u elasticsearch -n 160 --no-pager || true
      die "운영 설정 적용 후 재설정된 elastic 비밀번호도 인증되지 않습니다. 마지막 HTTP=${ES_AUTH_LAST_CODE:-unknown}"
    fi
    log "운영 설정 적용 후 elastic 인증 복구 완료"

    # Wizard에서 사용자가 지정한 비밀번호가 있으면 복구용 임시 비밀번호에서 다시 목표값으로 맞춘다.
    if [[ -n "${DESIRED_ELASTIC_PASSWORD:-}" && "$RECOVERY_PW" != "$DESIRED_ELASTIC_PASSWORD" ]]; then
      log "사용자 지정 ELASTIC_PASSWORD 재적용"
      pw_json="$(jq -n --arg p "$DESIRED_ELASTIC_PASSWORD" '{password:$p}')"
      resp="$(es_curl POST "/_security/user/${ELASTIC_USERNAME}/_password" "$pw_json" "$RECOVERY_PW")"
      if [[ "$(echo "$resp" | jq -r '.error.type? // empty')" != "" ]]; then
        die "운영 설정 후 ELASTIC_PASSWORD 재적용 실패: $resp"
      fi
      ELASTIC_PASSWORD="$DESIRED_ELASTIC_PASSWORD"
      if ! wait_for_es_auth "$ELASTIC_PASSWORD" 60; then
        die "운영 설정 후 사용자 지정 ELASTIC_PASSWORD 재적용 뒤 인증 실패. 마지막 HTTP=${ES_AUTH_LAST_CODE:-unknown}"
      fi
    else
      ELASTIC_PASSWORD="$RECOVERY_PW"
    fi
    save_secret ELASTIC_PASSWORD "$ELASTIC_PASSWORD"
  fi

  log "Elasticsearch 정상 응답 및 elastic 인증 확인"
fi

# ----------------------------- ILM & templates -----------------------------
overall_progress 66 "Index Template / ILM 90일 정책 구성"
create_ilm_policy() {
  [[ "$INDEX_MODE" == "plain" ]] && return 0

  local hot='{"actions":{}}' warm='null' del='null'
  if [[ "$INDEX_MODE" == "rollover" ]]; then
    hot="$(jq -n \
      --arg age "$ILM_ROLLOVER_MAX_AGE" \
      --arg size "$ILM_ROLLOVER_MAX_PRIMARY_SHARD_SIZE" \
      --arg docs "$ILM_ROLLOVER_MAX_DOCS" '
        {actions:{rollover:({}
          + (if $age!="" then {max_age:$age} else {} end)
          + (if $size!="" then {max_primary_shard_size:$size} else {} end)
          + (if $docs!="" then {max_docs:($docs|tonumber)} else {} end))}}')"
  fi

  if istrue "$ILM_WARM_ENABLED"; then
    warm="$(jq -n \
      --arg age "$ILM_WARM_MIN_AGE" \
      --argjson ro "$(istrue "$ILM_WARM_READONLY" && echo true || echo false)" \
      --argjson fm "$(istrue "$ILM_WARM_FORCE_MERGE" && echo true || echo false)" \
      --arg seg "$ILM_WARM_FORCE_MERGE_SEGMENTS" '
      {min_age:$age,actions:({}
        + (if $ro then {readonly:{}} else {} end)
        + (if $fm then {forcemerge:{max_num_segments:($seg|tonumber)}} else {} end))}')"
  fi

  if istrue "$ILM_DELETE_ENABLED"; then
    del="$(jq -n --arg age "$ILM_DELETE_MIN_AGE" '{min_age:$age,actions:{delete:{}}}')"
  fi

  local body
  body="$(jq -n \
    --argjson hot "$hot" \
    --argjson warm "$warm" \
    --argjson del "$del" '
    {policy:{phases:({hot:$hot}
      + (if $warm!=null then {warm:$warm} else {} end)
      + (if $del!=null then {delete:$del} else {} end))}}')"

  resp="$(es_curl PUT "/_ilm/policy/${ILM_POLICY_NAME}" "$body")"
  [[ "$(echo "$resp" | jq -r '.acknowledged // false')" == "true" ]] || die "ILM Policy 생성 실패: $resp"
  log "ILM Policy 적용: $ILM_POLICY_NAME"
}

create_index_template() {
  if [[ "$ES_INDEX_MODE" == "logsdb_columnar" ]]; then
    local running_version
    running_version="$(es_curl GET / | jq -r '.version.number // empty')"
    [[ -n "$running_version" ]] || die "Elasticsearch 실행 버전을 확인할 수 없습니다 (LogsDB Columnar)."
    dpkg --compare-versions "$running_version" ge 9.5.0 || die "LogsDB Columnar는 Elasticsearch 9.5.0 이상이 필요합니다. 현재: $running_version"
    warn "LogsDB Columnar 선택: Elasticsearch 9.5에서는 Technical Preview입니다. 매핑/라이선스/검색 호환성을 검증하세요."
  fi
  local lifecycle='{}'
  if [[ "$INDEX_MODE" == "daily" ]]; then
    lifecycle="$(jq -n --arg p "$ILM_POLICY_NAME" '{"index.lifecycle.name":$p}')"
  elif [[ "$INDEX_MODE" == "rollover" ]]; then
    lifecycle="$(jq -n --arg p "$ILM_POLICY_NAME" --arg a "$ILM_ROLLOVER_ALIAS" '{"index.lifecycle.name":$p,"index.lifecycle.rollover_alias":$a}')"
  fi

  local mappings='{}'
  if [[ -n "$INDEX_MAPPING_FILE" ]]; then
    [[ -f "$INDEX_MAPPING_FILE" ]] || die "INDEX_MAPPING_FILE 없음: $INDEX_MAPPING_FILE"
    jq empty "$INDEX_MAPPING_FILE" || die "INDEX_MAPPING_FILE JSON 오류"
    mappings="$(cat "$INDEX_MAPPING_FILE")"
  fi

  local body
  body="$(jq -n \
    --argjson patterns "$(csv_to_json_array "$INDEX_TEMPLATE_PATTERNS")" \
    --argjson priority "$INDEX_TEMPLATE_PRIORITY" \
    --arg dbmode "$ES_INDEX_MODE" \
    --arg shards "$INDEX_NUMBER_OF_SHARDS" \
    --arg replicas "$INDEX_NUMBER_OF_REPLICAS" \
    --arg refresh "$INDEX_REFRESH_INTERVAL" \
    --arg fields "$INDEX_TOTAL_FIELDS_LIMIT" \
    --argjson lifecycle "$lifecycle" \
    --argjson mappings "$mappings" '
    {
      index_patterns:$patterns,
      priority:$priority,
      template:{
        settings:({
          "index.mode":$dbmode,
          "number_of_shards":$shards,
          "number_of_replicas":$replicas,
          "refresh_interval":$refresh,
          "mapping.total_fields.limit":$fields
        } + $lifecycle),
        mappings:$mappings
      },
      _meta:{managed_by:"elk-auto-installer"}
    }')"
  resp="$(es_curl PUT "/_index_template/${INDEX_TEMPLATE_NAME}" "$body")"
  [[ "$(echo "$resp" | jq -r '.acknowledged // false')" == "true" ]] || die "Index Template 생성 실패 (ES_INDEX_MODE=$ES_INDEX_MODE): $resp"
  log "Index Template 적용: $INDEX_TEMPLATE_NAME (DB storage mode: $ES_INDEX_MODE)"

  if [[ "$INDEX_MODE" == "rollover" ]]; then
    local initial="${ILM_ROLLOVER_ALIAS}-${ILM_ROLLOVER_PATTERN}"
    local exists_code
    exists_code="$(es_http_code HEAD "/${initial}")"
    if [[ "$exists_code" == "404" ]]; then
      body="$(jq -n --arg a "$ILM_ROLLOVER_ALIAS" '{aliases:{($a):{is_write_index:true}}}')"
      resp="$(es_curl PUT "/${initial}" "$body")"
      [[ "$(echo "$resp" | jq -r '.acknowledged // false')" == "true" ]] || die "Rollover 초기 인덱스 생성 실패: $resp"
      log "Rollover 초기 인덱스 생성: $initial -> $ILM_ROLLOVER_ALIAS"
    fi
  fi
}

if istrue "$INSTALL_ELASTICSEARCH"; then
  create_ilm_policy
  create_index_template
  if istrue "$ILM_APPLY_TO_EXISTING" && [[ "$INDEX_MODE" == "daily" ]]; then
    existing_path="/${ILM_EXISTING_INDEX_PATTERNS}/_settings?allow_no_indices=true&ignore_unavailable=true&expand_wildcards=open"
    existing_body="$(jq -n --arg p "$ILM_POLICY_NAME" '{"index.lifecycle.name":$p}')"
    resp="$(es_curl PUT "$existing_path" "$existing_body" || true)"
    if echo "$resp" | jq -e '.error' >/dev/null 2>&1; then
      warn "기존 인덱스 ILM 적용 결과 확인 필요: $resp"
    else
      log "기존 인덱스에도 ILM 적용 시도: $ILM_EXISTING_INDEX_PATTERNS -> $ILM_POLICY_NAME"
    fi
  fi
fi

# ----------------------------- optional initial Kibana/Elastic user -----------------------------
if istrue "$INSTALL_ELASTICSEARCH" && istrue "$ES_SECURITY_ENABLED" && istrue "$KIBANA_CREATE_INITIAL_USER"; then
  [[ -n "$KIBANA_INITIAL_USER_NAME" ]] || die "KIBANA_CREATE_INITIAL_USER=true이지만 사용자명이 비어 있습니다."
  if [[ -z "$KIBANA_INITIAL_USER_PASSWORD" ]]; then
    _saved_user_pw="$(load_saved_secret KIBANA_INITIAL_USER_PASSWORD 2>/dev/null || true)"
    KIBANA_INITIAL_USER_PASSWORD="${_saved_user_pw:-$(random_secret)}"
  fi
  _roles_json="$(csv_to_json_array "$KIBANA_INITIAL_USER_ROLES")"
  _user_body="$(jq -n --arg p "$KIBANA_INITIAL_USER_PASSWORD" --argjson r "$_roles_json" '{password:$p,roles:$r,full_name:"ELK Wizard User"}')"
  _user_resp="$(es_curl POST "/_security/user/${KIBANA_INITIAL_USER_NAME}" "$_user_body")"
  if echo "$_user_resp" | jq -e '.error' >/dev/null 2>&1; then die "초기 사용자 생성 실패: $_user_resp"; fi
  save_secret KIBANA_INITIAL_USER_NAME "$KIBANA_INITIAL_USER_NAME"
  save_secret KIBANA_INITIAL_USER_PASSWORD "$KIBANA_INITIAL_USER_PASSWORD"
  save_secret KIBANA_INITIAL_USER_ROLES "$KIBANA_INITIAL_USER_ROLES"
  log "초기 Kibana/Elasticsearch 사용자 생성: $KIBANA_INITIAL_USER_NAME ($KIBANA_INITIAL_USER_ROLES)"
fi

# ----------------------------- Logstash user/role -----------------------------
overall_progress 72 "Logstash 계정/Role 및 Pipeline 구성"
if istrue "$INSTALL_LOGSTASH"; then
  if istrue "$ES_SECURITY_ENABLED"; then
    if [[ -z "$LOGSTASH_ES_PASSWORD" ]]; then
      SAVED_LS="$(load_saved_secret LOGSTASH_ES_PASSWORD 2>/dev/null || true)"
      LOGSTASH_ES_PASSWORD="${SAVED_LS:-$(random_secret)}"
    fi
    save_secret LOGSTASH_ES_PASSWORD "$LOGSTASH_ES_PASSWORD"

    role_body="$(jq -n \
      --argjson pats "$(csv_to_json_array "$INDEX_TEMPLATE_PATTERNS")" \
      '{cluster:["manage_index_templates","monitor","manage_ilm"],indices:[{names:$pats,privileges:["write","create","create_index","manage","manage_ilm","view_index_metadata"]}]}')"
    resp="$(es_curl PUT "/_security/role/${LOGSTASH_ES_ROLE}" "$role_body")"
    if echo "$resp" | jq -e '.error' >/dev/null 2>&1; then die "Logstash role 생성 실패: $resp"; fi

    user_body="$(jq -n --arg p "$LOGSTASH_ES_PASSWORD" --arg r "$LOGSTASH_ES_ROLE" '{password:$p,roles:[$r],full_name:"Internal Logstash Writer"}')"
    resp="$(es_curl POST "/_security/user/${LOGSTASH_ES_USERNAME}" "$user_body")"
    if echo "$resp" | jq -e '.error' >/dev/null 2>&1; then die "Logstash user 생성 실패: $resp"; fi
    log "Logstash 전용 계정/Role 구성: $LOGSTASH_ES_USERNAME / $LOGSTASH_ES_ROLE"
  fi

  mkdir -p "$LOGSTASH_PATH_DATA" "$LOGSTASH_PATH_LOGS" /etc/logstash/certs /etc/logstash/conf.d
  chown -R logstash:logstash "$LOGSTASH_PATH_DATA" "$LOGSTASH_PATH_LOGS" /etc/logstash/certs

  if istrue "$ES_SECURITY_ENABLED" && istrue "$ES_HTTP_TLS_ENABLED"; then
    cp -f "$ES_CA" /etc/logstash/certs/http_ca.crt
    chown logstash:logstash /etc/logstash/certs/http_ca.crt
    chmod 640 /etc/logstash/certs/http_ca.crt
  fi

  backup_file /etc/logstash/logstash.yml
  {
    echo "# Managed by ELK Auto Installer"
    echo "node.name: \"${LOGSTASH_NODE_NAME}\""
    echo "path.data: \"${LOGSTASH_PATH_DATA}\""
    echo "path.logs: \"${LOGSTASH_PATH_LOGS}\""
    if [[ "$LOGSTASH_PIPELINE_WORKERS" != "0" ]]; then echo "pipeline.workers: ${LOGSTASH_PIPELINE_WORKERS}"; fi
    echo "pipeline.batch.size: ${LOGSTASH_PIPELINE_BATCH_SIZE}"
    echo "pipeline.batch.delay: ${LOGSTASH_PIPELINE_BATCH_DELAY}"
    echo "config.reload.automatic: ${LOGSTASH_CONFIG_RELOAD_AUTOMATIC}"
    echo "config.reload.interval: \"${LOGSTASH_CONFIG_RELOAD_INTERVAL}\""
    echo "queue.type: ${LOGSTASH_QUEUE_TYPE}"
    echo "queue.max_bytes: ${LOGSTASH_QUEUE_MAX_BYTES}"
    echo "queue.page_capacity: ${LOGSTASH_QUEUE_PAGE_CAPACITY}"
    echo "queue.drain: ${LOGSTASH_QUEUE_DRAIN}"
    echo "dead_letter_queue.enable: ${LOGSTASH_DEAD_LETTER_QUEUE}"
    echo "dead_letter_queue.max_bytes: ${LOGSTASH_DLQ_MAX_BYTES}"
    echo "api.enabled: ${LOGSTASH_API_ENABLED}"
    echo "api.http.host: \"${LOGSTASH_API_HOST}\""
    echo "api.http.port: ${LOGSTASH_API_PORT}"
    if [[ -n "$LOGSTASH_EXTRA_CONFIG_FILE" ]]; then
      [[ -f "$LOGSTASH_EXTRA_CONFIG_FILE" ]] || die "LOGSTASH_EXTRA_CONFIG_FILE 없음: $LOGSTASH_EXTRA_CONFIG_FILE"
      echo "# ---- user extra config ----"
      cat "$LOGSTASH_EXTRA_CONFIG_FILE"
    fi
  } >/etc/logstash/logstash.yml
  chown root:logstash /etc/logstash/logstash.yml
  chmod 640 /etc/logstash/logstash.yml

  # jvm.options를 안전하게 수정
  backup_file /etc/logstash/jvm.options
  sed -ri "s/^-Xms.*/-Xms${LOGSTASH_HEAP_MIN}/" /etc/logstash/jvm.options
  sed -ri "s/^-Xmx.*/-Xmx${LOGSTASH_HEAP_MAX}/" /etc/logstash/jvm.options

  cat >/etc/logstash/pipelines.yml <<EOF_PIPELINES
- pipeline.id: ${LOGSTASH_PIPELINE_ID}
  path.config: "/etc/logstash/conf.d/*.conf"
EOF_PIPELINES
  chown root:logstash /etc/logstash/pipelines.yml
  chmod 640 /etc/logstash/pipelines.yml

  # Logstash keystore: 비밀번호를 conf에 평문 저장하지 않음
  if istrue "$ES_SECURITY_ENABLED"; then
    # v2.9.4: logstash-keystore create asks "Continue without password protection? [y/N]" when
    # LOGSTASH_KEYSTORE_PASS is unset. Under systemd-run stdin is empty, so it aborted with exit 1
    # (only "Using bundled JDK" was visible because stdout was sent to /dev/null). Answer "y"
    # explicitly and surface the real error message if it still fails.
    if [[ ! -f /etc/logstash/logstash.keystore ]]; then
      ls_ks_out="$(printf 'y\n' | /usr/share/logstash/bin/logstash-keystore --path.settings /etc/logstash create 2>&1)" \
        || die "Logstash keystore 생성 실패: ${ls_ks_out}"
    fi
    /usr/share/logstash/bin/logstash-keystore --path.settings /etc/logstash remove LS_ES_USER >/dev/null 2>&1 || true
    /usr/share/logstash/bin/logstash-keystore --path.settings /etc/logstash remove LS_ES_PASSWORD >/dev/null 2>&1 || true
    ls_ks_out="$(printf '%s' "$LOGSTASH_ES_USERNAME" | /usr/share/logstash/bin/logstash-keystore --path.settings /etc/logstash add LS_ES_USER --stdin 2>&1)" \
      || die "Logstash keystore LS_ES_USER 추가 실패: ${ls_ks_out}"
    ls_ks_out="$(printf '%s' "$LOGSTASH_ES_PASSWORD" | /usr/share/logstash/bin/logstash-keystore --path.settings /etc/logstash add LS_ES_PASSWORD --stdin 2>&1)" \
      || die "Logstash keystore LS_ES_PASSWORD 추가 실패: ${ls_ks_out}"
    chown logstash:root /etc/logstash/logstash.keystore
    chmod 600 /etc/logstash/logstash.keystore
  fi

  if istrue "$FILE_INGEST_MANAGER_ENABLED"; then
    mkdir -p "$FILE_INGEST_STAGING_DIR" "$FILE_INGEST_STATE_DIR" "$FILE_INGEST_BACKUP_DIR" \
      "$FILE_INGEST_DUPLICATE_DIR" "$FILE_INGEST_QUARANTINE_DIR" "$(dirname "$FILE_INGEST_COMPLETED_LOG")"
    chown -R logstash:logstash "$FILE_INGEST_STAGING_DIR"
    touch "$FILE_INGEST_COMPLETED_LOG"
    chown logstash:logstash "$FILE_INGEST_COMPLETED_LOG"
    chmod 640 "$FILE_INGEST_COMPLETED_LOG"
    IFS=',' read -ra _ingest_roots <<< "$FILE_INGEST_SOURCE_DIRS"
    for _root in "${_ingest_roots[@]}"; do
      _root="$(echo "$_root" | xargs)"; [[ -n "$_root" ]] || continue
      mkdir -p "$_root"
      chown "$FILE_INGEST_SOURCE_OWNER:$FILE_INGEST_SOURCE_GROUP" "$_root" 2>/dev/null || warn "source 소유권 적용 실패: $_root"
      chmod "$FILE_INGEST_SOURCE_MODE" "$_root" 2>/dev/null || true
    done
  fi

  if [[ -s "$SCRIPT_DIR/custom-pipeline.conf" ]]; then
    # v2.9.4: Config Wizard에서 직접 수정한 pipeline을 그대로 사용한다. (설정값으로부터 자동 생성하지 않음)
    log "사용자 지정 Logstash pipeline 사용 (custom-pipeline.conf -> $LOGSTASH_PIPELINE_FILE)"
    cp -f "$SCRIPT_DIR/custom-pipeline.conf" "$LOGSTASH_PIPELINE_FILE"
  else
  log "Logstash pipeline 생성 ($LOGSTASH_PROFILE)"
  if [[ "$LOGSTASH_PROFILE" == "proxysg" ]]; then
    cat >"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_LS
input {
  file {
    path => ["${PROXYSG_MAIN_PROCESS_DIR}/${PROXYSG_FILE_GLOB}"]
    mode => "read"
    file_completed_action => "delete"
    sincedb_path => "${PROXYSG_MAIN_SINCEDB}"
    type => "edge-http"
    discover_interval => ${PROXYSG_LOGSTASH_DISCOVER_INTERVAL}
    max_open_files => ${PROXYSG_LOGSTASH_MAX_OPEN_FILES}
  }
  file {
    path => ["${PROXYSG_SSL_PROCESS_DIR}/${PROXYSG_FILE_GLOB}"]
    mode => "read"
    file_completed_action => "delete"
    sincedb_path => "${PROXYSG_SSL_SINCEDB}"
    type => "edge-https"
    discover_interval => ${PROXYSG_LOGSTASH_DISCOVER_INTERVAL}
    max_open_files => ${PROXYSG_LOGSTASH_MAX_OPEN_FILES}
  }
EOF_PROXYSG_LS
    if istrue "$PROXYSG_CLOUD_ENABLED"; then
      cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_CLOUD_IN
  file {
    path => ["${PROXYSG_CLOUD_PROCESS_DIR}/${PROXYSG_FILE_GLOB}"]
    mode => "read"
    file_completed_action => "delete"
    sincedb_path => "${PROXYSG_CLOUD_SINCEDB}"
    type => "cloud"
    discover_interval => ${PROXYSG_LOGSTASH_DISCOVER_INTERVAL}
    max_open_files => ${PROXYSG_LOGSTASH_MAX_OPEN_FILES}
  }
EOF_PROXYSG_CLOUD_IN
    fi
    printf '}\n' >>"$LOGSTASH_PIPELINE_FILE"
    if istrue "$PROXYSG_CSV_FILTER_ENABLED"; then
      [[ -f "$SCRIPT_DIR/proxysg-log-filter.conf" ]] || die "필수 파일 없음: $SCRIPT_DIR/proxysg-log-filter.conf"
      render_proxysg_filter "$SCRIPT_DIR/proxysg-log-filter.conf" >>"$LOGSTASH_PIPELINE_FILE"
    else
      printf '\nfilter { if ![message] or [message] =~ /^\s*#/ or [message] =~ /^\s*$/ { drop { } } }\n' >>"$LOGSTASH_PIPELINE_FILE"
    fi
    cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_OUT
output {
  if [type] == "edge-http" {
    elasticsearch {
      hosts => ["${LOGSTASH_ES_HOST}"]
EOF_PROXYSG_OUT
    if istrue "$ES_SECURITY_ENABLED"; then
      cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_AUTH'
      user => "${LS_ES_USER}"
      password => "${LS_ES_PASSWORD}"
EOF_PROXYSG_AUTH
      if istrue "$ES_HTTP_TLS_ENABLED"; then cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_TLS'
      ssl_enabled => true
      ssl_certificate_authorities => ["/etc/logstash/certs/http_ca.crt"]
EOF_PROXYSG_TLS
      fi
    fi
    cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_MAIN_OUT
      manage_template => false
      ilm_enabled => false
      index => "${PROXYSG_MAIN_INDEX_PREFIX}-%{+${INDEX_DATE_PATTERN}}"
    }
  } else if [type] == "edge-https" {
    elasticsearch {
      hosts => ["${LOGSTASH_ES_HOST}"]
EOF_PROXYSG_MAIN_OUT
    if istrue "$ES_SECURITY_ENABLED"; then
      cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_AUTH2'
      user => "${LS_ES_USER}"
      password => "${LS_ES_PASSWORD}"
EOF_PROXYSG_AUTH2
      if istrue "$ES_HTTP_TLS_ENABLED"; then cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_TLS2'
      ssl_enabled => true
      ssl_certificate_authorities => ["/etc/logstash/certs/http_ca.crt"]
EOF_PROXYSG_TLS2
      fi
    fi
    cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_SSL_OUT
      manage_template => false
      ilm_enabled => false
      index => "${PROXYSG_SSL_INDEX_PREFIX}-%{+${INDEX_DATE_PATTERN}}"
    }
  }
EOF_PROXYSG_SSL_OUT
    if istrue "$PROXYSG_CLOUD_ENABLED"; then
      cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_CLOUD_OUT
  if [type] == "cloud" {
    elasticsearch {
      hosts => ["${LOGSTASH_ES_HOST}"]
EOF_PROXYSG_CLOUD_OUT
      if istrue "$ES_SECURITY_ENABLED"; then
        cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_AUTH3'
      user => "${LS_ES_USER}"
      password => "${LS_ES_PASSWORD}"
EOF_PROXYSG_AUTH3
        if istrue "$ES_HTTP_TLS_ENABLED"; then cat >>"$LOGSTASH_PIPELINE_FILE" <<'EOF_PROXYSG_TLS3'
      ssl_enabled => true
      ssl_certificate_authorities => ["/etc/logstash/certs/http_ca.crt"]
EOF_PROXYSG_TLS3
        fi
      fi
      cat >>"$LOGSTASH_PIPELINE_FILE" <<EOF_PROXYSG_CLOUD_OUT2
      manage_template => false
      ilm_enabled => false
      index => "${PROXYSG_CLOUD_INDEX_PREFIX}-%{+${INDEX_DATE_PATTERN}}"
    }
  }
EOF_PROXYSG_CLOUD_OUT2
    fi
    printf '}\n' >>"$LOGSTASH_PIPELINE_FILE"
  else
  {
    echo "input {"
    if istrue "$LS_TCP_ENABLED"; then
      echo "  tcp { host => \"${LS_TCP_HOST}\" port => ${LS_TCP_PORT} codec => ${LS_TCP_CODEC} }"
    fi
    if istrue "$LS_UDP_ENABLED"; then
      echo "  udp { host => \"${LS_UDP_HOST}\" port => ${LS_UDP_PORT} codec => ${LS_UDP_CODEC} }"
    fi
    if istrue "$LS_SYSLOG_ENABLED"; then
      echo "  syslog { host => \"${LS_SYSLOG_HOST}\" port => ${LS_SYSLOG_PORT} }"
    fi
    if istrue "$LS_BEATS_ENABLED"; then
      echo "  beats { host => \"${LS_BEATS_HOST}\" port => ${LS_BEATS_PORT} }"
    fi
    if istrue "$LS_HTTP_ENABLED"; then
      echo "  http { host => \"${LS_HTTP_HOST}\" port => ${LS_HTTP_PORT} codec => ${LS_HTTP_CODEC} }"
    fi
    if istrue "$LS_FILE_ENABLED"; then
      echo "  file {"
      echo "    path => $(csv_to_ls_array "$LS_FILE_PATHS")"
      [[ -n "$LS_FILE_EXCLUDE" ]] && echo "    exclude => $(csv_to_ls_array "$LS_FILE_EXCLUDE")"
      echo "    mode => \"${LS_FILE_MODE}\""
      echo "    start_position => \"${LS_FILE_START_POSITION}\""
      echo "    sincedb_path => \"${LS_FILE_SINCEDB_PATH}\""
      echo "    codec => ${LS_FILE_CODEC}"
      [[ -n "$LS_FILE_IGNORE_OLDER" ]] && echo "    ignore_older => \"${LS_FILE_IGNORE_OLDER}\""
      [[ -n "$LS_FILE_CLOSE_OLDER" ]] && echo "    close_older => \"${LS_FILE_CLOSE_OLDER}\""
      if [[ "$LS_FILE_MODE" == "read" ]]; then
        echo "    file_completed_action => \"${LS_FILE_COMPLETED_ACTION}\""
        if [[ "$LS_FILE_COMPLETED_ACTION" =~ ^(log|log_and_delete)$ ]]; then
          echo "    file_completed_log_path => \"${LS_FILE_COMPLETED_LOG_PATH}\""
        fi
      fi
      echo "  }"
    fi
    echo "}"
    echo
    echo "filter {"
    if istrue "$LS_DROP_EMPTY_MESSAGE"; then
      echo '  if ![message] or [message] == "" { drop { } }'
    fi
    if istrue "$LS_PARSE_JSON_MESSAGE"; then
      if [[ -n "$LS_JSON_TARGET_FIELD" ]]; then
        echo "  json { source => \"${LS_JSON_SOURCE_FIELD}\" target => \"${LS_JSON_TARGET_FIELD}\" skip_on_invalid_json => true }"
      else
        echo "  json { source => \"${LS_JSON_SOURCE_FIELD}\" skip_on_invalid_json => true }"
      fi
    fi
    if [[ -n "$LS_DATE_SOURCE_FIELD" && -n "$LS_DATE_MATCH" ]]; then
      echo "  date { match => [\"${LS_DATE_SOURCE_FIELD}\", \"${LS_DATE_MATCH}\"] target => \"${LS_DATE_TARGET_FIELD}\" timezone => \"${LS_DATE_TIMEZONE}\" }"
    fi
    if [[ -n "$LS_CUSTOM_FILTER_FILE" ]]; then
      [[ -f "$LS_CUSTOM_FILTER_FILE" ]] || die "LS_CUSTOM_FILTER_FILE 없음: $LS_CUSTOM_FILTER_FILE"
      cat "$LS_CUSTOM_FILTER_FILE"
    fi
    echo "}"
    echo
    echo "output {"
    if istrue "$ES_SECURITY_ENABLED"; then
      echo "  elasticsearch {"
      echo "    hosts => [\"${LOGSTASH_ES_HOST}\"]"
      echo '    user => "${LS_ES_USER}"'
      echo '    password => "${LS_ES_PASSWORD}"'
      if istrue "$ES_HTTP_TLS_ENABLED"; then
        echo "    ssl_enabled => true"
        echo "    ssl_certificate_authorities => [\"/etc/logstash/certs/http_ca.crt\"]"
      fi
    else
      echo "  elasticsearch {"
      echo "    hosts => [\"${LOGSTASH_ES_HOST}\"]"
    fi
    echo "    manage_template => false"
    echo "    ilm_enabled => false"
    case "$INDEX_MODE" in
      daily) echo "    index => \"${INDEX_PREFIX}-%{+${INDEX_DATE_PATTERN}}\"" ;;
      rollover) echo "    index => \"${ILM_ROLLOVER_ALIAS}\"" ;;
      plain) echo "    index => \"${INDEX_PREFIX}\"" ;;
    esac
    echo "  }"
    if istrue "$LS_STDOUT_DEBUG"; then
      echo "  stdout { codec => rubydebug }"
    fi
    echo "}"
  } >"$LOGSTASH_PIPELINE_FILE"
  fi
  fi
  chown root:logstash "$LOGSTASH_PIPELINE_FILE"
  chmod 640 "$LOGSTASH_PIPELINE_FILE"

  # logstash-keystore is executed as root above and can create Log4j files as root.
  # Repair runtime ownership immediately before running Logstash as the logstash user.
  # This prevents RollingFileManager "Permission denied" for logstash-*.log.
  install -d -o logstash -g logstash -m 0755 "$LOGSTASH_PATH_LOGS"
  chown -R logstash:logstash "$LOGSTASH_PATH_LOGS"
  find "$LOGSTASH_PATH_LOGS" -type d -exec chmod u+rwx,g+rx,o+rx {} + 2>/dev/null || true
  find "$LOGSTASH_PATH_LOGS" -type f -exec chmod u+rw,g+r,o-rwx {} + 2>/dev/null || true
  log "Logstash 로그 디렉터리 권한 정리: $LOGSTASH_PATH_LOGS -> logstash:logstash"

  log "Logstash 설정 문법 검사"
  # 재실행 시 이미 실행 중인 Logstash의 persisted queue/path.data lock과
  # 설정 검사(-t)가 충돌하지 않도록 검사 전용 임시 data/logs 경로를 사용합니다.
  _ls_test_root="$(mktemp -d /tmp/elk-logstash-configtest.XXXXXX)"
  _ls_test_data="${_ls_test_root}/data"
  _ls_test_logs="${_ls_test_root}/logs"

  # mktemp creates the parent directory as root:root mode 0700.
  # The Logstash config test runs as user 'logstash', so the parent directory
  # must also be traversable by that user.
  chown logstash:logstash "$_ls_test_root"
  chmod 0750 "$_ls_test_root"
  install -d -o logstash -g logstash -m 0750 "$_ls_test_data" "$_ls_test_logs"
  _ls_test_out=""
  if ! _ls_test_out="$(runuser -u logstash -- /usr/share/logstash/bin/logstash \
      --path.settings /etc/logstash \
      --path.data "$_ls_test_data" \
      --path.logs "$_ls_test_logs" \
      -t 2>&1)"; then
    printf '%s\n' "$_ls_test_out" >&2
    rm -rf "$_ls_test_root"
    die "Logstash configuration test 실패"
  fi
  printf '%s\n' "$_ls_test_out"
  rm -rf "$_ls_test_root"
fi

# ----------------------------- Kibana -----------------------------
overall_progress 80 "Kibana 연결 및 Data View 구성"
if istrue "$INSTALL_KIBANA"; then
  mkdir -p /etc/kibana/certs
  if istrue "$ES_SECURITY_ENABLED" && istrue "$ES_HTTP_TLS_ENABLED"; then
    cp -f "$ES_CA" /etc/kibana/certs/http_ca.crt
    chown kibana:kibana /etc/kibana/certs/http_ca.crt
    chmod 640 /etc/kibana/certs/http_ca.crt
  fi

  # v2.9.4: Kibana 로그인 비활성 = Kibana anonymous provider + 읽기 전용(viewer) 서비스 계정
  KIBANA_ANON_USER="kibana_anonymous"
  KIBANA_ANON_PASSWORD=""
  if istrue "$ES_SECURITY_ENABLED"; then
    if istrue "$KIBANA_LOGIN_ENABLED"; then
      es_curl DELETE "/_security/user/${KIBANA_ANON_USER}" >/dev/null 2>&1 || true
    else
      KIBANA_ANON_PASSWORD="$(load_saved_secret KIBANA_ANON_PASSWORD 2>/dev/null || true)"
      [[ -n "$KIBANA_ANON_PASSWORD" ]] || KIBANA_ANON_PASSWORD="$(random_secret)"
      save_secret KIBANA_ANON_PASSWORD "$KIBANA_ANON_PASSWORD"
      _anon_body="$(jq -n --arg p "$KIBANA_ANON_PASSWORD" '{password:$p,roles:["viewer"],full_name:"Kibana anonymous (read-only)"}')"
      _anon_resp="$(es_curl POST "/_security/user/${KIBANA_ANON_USER}" "$_anon_body")"
      if echo "$_anon_resp" | jq -e '.error' >/dev/null 2>&1; then die "Kibana 익명 접속 계정 생성 실패: $_anon_resp"; fi
      log "Kibana 로그인 비활성: 읽기 전용 익명 계정 ${KIBANA_ANON_USER}(viewer)으로 접속합니다."
    fi
  fi

  backup_file /etc/kibana/kibana.yml
  {
    echo "# Managed by ELK Auto Installer"
    echo "server.name: \"${KIBANA_SERVER_NAME}\""
    echo "server.host: \"${KIBANA_SERVER_HOST}\""
    echo "server.port: ${KIBANA_SERVER_PORT}"
    [[ -n "$KIBANA_PUBLIC_BASE_URL" ]] && echo "server.publicBaseUrl: \"${KIBANA_PUBLIC_BASE_URL}\""
    echo "elasticsearch.hosts: [\"${KIBANA_ES_HOST}\"]"
    if istrue "$ES_SECURITY_ENABLED" && istrue "$ES_HTTP_TLS_ENABLED"; then
      echo "elasticsearch.ssl.certificateAuthorities: [\"/etc/kibana/certs/http_ca.crt\"]"
      echo "elasticsearch.ssl.verificationMode: \"${KIBANA_ES_SSL_VERIFICATION_MODE}\""
    fi
    echo "logging.root.level: \"${KIBANA_LOG_LEVEL}\""
    if istrue "$ES_SECURITY_ENABLED"; then
      [[ -z "$KIBANA_SESSION_IDLE_TIMEOUT" ]] || echo "xpack.security.session.idleTimeout: \"${KIBANA_SESSION_IDLE_TIMEOUT}\""
      if ! istrue "$KIBANA_LOGIN_ENABLED"; then
        echo "xpack.security.authc.providers:"
        echo "  anonymous.anonymous1:"
        echo "    order: 0"
        echo "    credentials:"
        echo "      username: \"${KIBANA_ANON_USER}\""
        echo "      password: \"${KIBANA_ANON_PASSWORD}\""
        echo "  basic.basic1:"
        echo "    order: 1"
      fi
    fi
    if [[ -n "$KIBANA_EXTRA_CONFIG_FILE" ]]; then
      [[ -f "$KIBANA_EXTRA_CONFIG_FILE" ]] || die "KIBANA_EXTRA_CONFIG_FILE 없음: $KIBANA_EXTRA_CONFIG_FILE"
      echo "# ---- user extra config ----"
      cat "$KIBANA_EXTRA_CONFIG_FILE"
    fi
  } >/etc/kibana/kibana.yml
  chown root:kibana /etc/kibana/kibana.yml
  chmod 660 /etc/kibana/kibana.yml

  # Kibana keystore 생성
  if [[ ! -f /etc/kibana/kibana.keystore ]]; then
    env KBN_PATH_CONF=/etc/kibana /usr/share/kibana/bin/kibana-keystore create >/dev/null
  fi

  kibana_keystore_set() {
    local k="$1" v="$2"
    env KBN_PATH_CONF=/etc/kibana /usr/share/kibana/bin/kibana-keystore remove "$k" >/dev/null 2>&1 || true
    printf '%s' "$v" | env KBN_PATH_CONF=/etc/kibana /usr/share/kibana/bin/kibana-keystore add "$k" --stdin >/dev/null
  }

  if istrue "$ES_SECURITY_ENABLED"; then
    # 기존 keystore에 토큰이 있어도 idempotency를 위해 새 토큰을 생성해 교체
    es_curl DELETE "/_security/service/elastic/kibana/credential/token/${KIBANA_SERVICE_TOKEN_NAME}" >/dev/null 2>&1 || true
    # v2.9.4: this endpoint rejects any request body on Elasticsearch 9.x
    # ("request [POST ...] does not support having a body"), so send no -d at all.
    token_resp="$(es_curl POST "/_security/service/elastic/kibana/credential/token/${KIBANA_SERVICE_TOKEN_NAME}")"
    KIBANA_SERVICE_TOKEN="$(echo "$token_resp" | jq -r '.token.value // empty')"
    [[ -n "$KIBANA_SERVICE_TOKEN" ]] || die "Kibana service token 생성 실패: $token_resp"
    kibana_keystore_set elasticsearch.serviceAccountToken "$KIBANA_SERVICE_TOKEN"
    save_secret KIBANA_SERVICE_TOKEN "$KIBANA_SERVICE_TOKEN"
  fi

  [[ -n "$KIBANA_SECURITY_ENCRYPTION_KEY" ]] || KIBANA_SECURITY_ENCRYPTION_KEY="$(load_saved_secret KIBANA_SECURITY_ENCRYPTION_KEY 2>/dev/null || random_secret)"
  [[ -n "$KIBANA_REPORTING_ENCRYPTION_KEY" ]] || KIBANA_REPORTING_ENCRYPTION_KEY="$(load_saved_secret KIBANA_REPORTING_ENCRYPTION_KEY 2>/dev/null || random_secret)"
  [[ -n "$KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY" ]] || KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY="$(load_saved_secret KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY 2>/dev/null || random_secret)"
  save_secret KIBANA_SECURITY_ENCRYPTION_KEY "$KIBANA_SECURITY_ENCRYPTION_KEY"
  save_secret KIBANA_REPORTING_ENCRYPTION_KEY "$KIBANA_REPORTING_ENCRYPTION_KEY"
  save_secret KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY "$KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY"
  kibana_keystore_set xpack.security.encryptionKey "$KIBANA_SECURITY_ENCRYPTION_KEY"
  kibana_keystore_set xpack.reporting.encryptionKey "$KIBANA_REPORTING_ENCRYPTION_KEY"
  kibana_keystore_set xpack.encryptedSavedObjects.encryptionKey "$KIBANA_SAVED_OBJECTS_ENCRYPTION_KEY"
  chown kibana:kibana /etc/kibana/kibana.keystore
  chmod 600 /etc/kibana/kibana.keystore
fi

# ----------------------------- Nginx reverse proxy -----------------------------
overall_progress 84 "Nginx HTTPS Reverse Proxy 구성"
if istrue "$INSTALL_NGINX"; then
  [[ "$NGINX_TLS_MODE" == "selfsigned" || ( -s "$NGINX_TLS_CERT_FILE" && -s "$NGINX_TLS_KEY_FILE" ) ]] || die "Nginx TLS 인증서/키를 찾을 수 없습니다."
  if [[ "$NGINX_TLS_MODE" == "selfsigned" && ( ! -s "$NGINX_TLS_CERT_FILE" || ! -s "$NGINX_TLS_KEY_FILE" ) ]]; then
    _nginx_cn="$NGINX_TLS_CN"
    if [[ -z "$_nginx_cn" ]]; then _nginx_cn="$(hostname -I 2>/dev/null | awk '{print $1}')"; fi
    [[ -n "$_nginx_cn" ]] || _nginx_cn="$(hostname -f 2>/dev/null || hostname)"
    mkdir -p "$(dirname "$NGINX_TLS_CERT_FILE")" "$(dirname "$NGINX_TLS_KEY_FILE")"
    _san="DNS:${_nginx_cn}"
    if [[ "$_nginx_cn" =~ ^[0-9a-fA-F:.]+$ ]]; then _san="IP:${_nginx_cn}"; fi
    openssl req -x509 -nodes -days "$NGINX_TLS_DAYS" -newkey rsa:2048 \
      -keyout "$NGINX_TLS_KEY_FILE" -out "$NGINX_TLS_CERT_FILE" \
      -subj "/C=KR/ST=Seoul/L=Seoul/O=IT/CN=${_nginx_cn}" -addext "subjectAltName=${_san}" >/dev/null 2>&1
    chmod 600 "$NGINX_TLS_KEY_FILE"; chmod 644 "$NGINX_TLS_CERT_FILE"
    log "Nginx self-signed 인증서 생성: CN=$_nginx_cn"
  fi
  if istrue "$NGINX_DISABLE_DEFAULT_SITE"; then rm -f /etc/nginx/sites-enabled/default; fi
  cat >/etc/nginx/conf.d/kibana.conf <<EOF_NGINX
server {
    listen ${NGINX_HTTP_PORT};
    server_name ${NGINX_SERVER_NAME};
$(istrue "$NGINX_REDIRECT_HTTP_TO_HTTPS" && echo "    return 301 https://\$host\$request_uri;" || echo "    location / { proxy_pass http://${NGINX_PROXY_HOST}:${NGINX_PROXY_PORT}; }")
}

server {
    listen ${NGINX_HTTPS_PORT} ssl;
    server_name ${NGINX_SERVER_NAME};

    ssl_certificate ${NGINX_TLS_CERT_FILE};
    ssl_certificate_key ${NGINX_TLS_KEY_FILE};
    ssl_protocols ${NGINX_TLS_PROTOCOLS};
    ssl_ciphers ${NGINX_TLS_CIPHERS};
    client_max_body_size ${NGINX_CLIENT_MAX_BODY_SIZE};

    location / {
        proxy_pass http://${NGINX_PROXY_HOST}:${NGINX_PROXY_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_cache_bypass \$http_upgrade;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF_NGINX
  nginx -t || die "Nginx configuration test 실패"
  log "Nginx Reverse Proxy 구성 완료: ${NGINX_HTTP_PORT} -> HTTPS ${NGINX_HTTPS_PORT} -> Kibana ${NGINX_PROXY_HOST}:${NGINX_PROXY_PORT}"
fi

# ----------------------------- ProxySG MAIN/SSL copy/backup process -----------------------------
overall_progress 87 "MAIN/SSL 자동 복사·백업 처리 구성"
if istrue "$PROXYSG_FLOW_ENABLED"; then
  [[ -f "$SCRIPT_DIR/proxysg-log-process.sh" ]] || die "필수 파일 없음: $SCRIPT_DIR/proxysg-log-process.sh"
  # v2.9.4: Config Wizard에서 스크립트를 수정했을 수 있으므로 설치 전에 문법을 검사한다.
  bash -n "$SCRIPT_DIR/proxysg-log-process.sh" || die "proxysg-log-process.sh 문법 오류: Config Wizard에서 수정한 스크립트를 확인하세요."
  install -m 750 "$SCRIPT_DIR/proxysg-log-process.sh" "$PROXYSG_PROCESS_SCRIPT"
  touch "$PROXYSG_PROCESS_LOG"; chmod 640 "$PROXYSG_PROCESS_LOG"
  # 이전 버전이 같은 처리를 다른 이름으로 등록해 두었다면 정리한다. (이름 변경 후 같은 처리가 두 번 실행되는 것을 방지)
  if [[ -e /etc/cron.d/elk-guide-log-process || -e /usr/local/sbin/elk-guide-log-process ]]; then
    log "이전 이름으로 등록된 파일 처리 스케줄/스크립트를 정리합니다."
    rm -f /etc/cron.d/elk-guide-log-process /usr/local/sbin/elk-guide-log-process
  fi
  cat >/etc/cron.d/elk-proxysg-log-process <<EOF_PROXYSG_CRON
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
${PROXYSG_PROCESS_CRON} root ${PROXYSG_PROCESS_SCRIPT} /etc/elk-auto/elk.env >> ${PROXYSG_PROCESS_LOG} 2>&1
EOF_PROXYSG_CRON
  chmod 644 /etc/cron.d/elk-proxysg-log-process
  log "로그 처리 스크립트 cron 등록: $PROXYSG_PROCESS_CRON"
fi

# ----------------------------- managed file ingest / ops / monitoring -----------------------------
overall_progress 89 "운영/모니터링 자동화 구성"
mkdir -p /etc/elk-auto
install -m 600 "$ENV_FILE" /etc/elk-auto/elk.env

if [[ -f "$SCRIPT_DIR/elk-ops.sh" ]]; then
  install -m 750 "$SCRIPT_DIR/elk-ops.sh" /usr/local/sbin/elk-ops
fi
if [[ -f "$SCRIPT_DIR/check-elk.sh" ]]; then
  install -m 750 "$SCRIPT_DIR/check-elk.sh" /usr/local/sbin/elk-check
fi

if istrue "$FILE_INGEST_MANAGER_ENABLED"; then
  [[ -f "$SCRIPT_DIR/log-ingest-manager.sh" ]] || die "필수 파일 없음: $SCRIPT_DIR/log-ingest-manager.sh"
  install -m 750 "$SCRIPT_DIR/log-ingest-manager.sh" /usr/local/sbin/elk-log-ingest-manager
  cat >/etc/systemd/system/elk-log-ingest.service <<EOF_INGEST_SERVICE
[Unit]
Description=ELK Managed File Ingest Reconciler
After=network-online.target logstash.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/elk-log-ingest-manager /etc/elk-auto/elk.env run
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
EOF_INGEST_SERVICE
  cat >/etc/systemd/system/elk-log-ingest.timer <<EOF_INGEST_TIMER
[Unit]
Description=Run ELK Managed File Ingest periodically

[Timer]
OnBootSec=2min
OnUnitActiveSec=${FILE_INGEST_SCAN_INTERVAL}
RandomizedDelaySec=${FILE_INGEST_TIMER_RANDOM_DELAY}
Persistent=true
Unit=elk-log-ingest.service

[Install]
WantedBy=timers.target
EOF_INGEST_TIMER

  cat >/etc/logrotate.d/elk-file-ingest <<EOF_INGEST_ROTATE
${FILE_INGEST_LOG} ${FILE_INGEST_COMPLETED_LOG} {
  daily
  rotate 30
  compress
  delaycompress
  missingok
  notifempty
  copytruncate
}
EOF_INGEST_ROTATE
fi

if istrue "$HEALTH_MONITOR_ENABLED"; then
  [[ -f "$SCRIPT_DIR/elk-health-monitor.sh" ]] || die "필수 파일 없음: $SCRIPT_DIR/elk-health-monitor.sh"
  install -m 750 "$SCRIPT_DIR/elk-health-monitor.sh" /usr/local/sbin/elk-health-monitor
  cat >/etc/systemd/system/elk-health-monitor.service <<EOF_HEALTH_SERVICE
[Unit]
Description=ELK Health Monitor
After=network-online.target elasticsearch.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/elk-health-monitor /etc/elk-auto/elk.env
Nice=10
EOF_HEALTH_SERVICE
  cat >/etc/systemd/system/elk-health-monitor.timer <<EOF_HEALTH_TIMER
[Unit]
Description=Run ELK Health Monitor periodically

[Timer]
OnBootSec=3min
OnUnitActiveSec=${HEALTH_MONITOR_INTERVAL}
RandomizedDelaySec=${HEALTH_MONITOR_RANDOM_DELAY}
Persistent=true
Unit=elk-health-monitor.service

[Install]
WantedBy=timers.target
EOF_HEALTH_TIMER
  cat >/etc/logrotate.d/elk-health-monitor <<EOF_HEALTH_ROTATE
${HEALTH_MONITOR_LOG} {
  daily
  rotate 30
  compress
  delaycompress
  missingok
  notifempty
  copytruncate
}
EOF_HEALTH_ROTATE
fi
systemctl daemon-reload

# ----------------------------- existing ELK adopt tool -----------------------------
if [[ -f "$SCRIPT_DIR/elk-oneclick-adopt.sh" ]]; then
  install -m 755 "$SCRIPT_DIR/elk-oneclick-adopt.sh" /usr/local/sbin/elk-oneclick-adopt
  log "기존 ELK 등록 도구 설치: /usr/local/sbin/elk-oneclick-adopt"
fi

# ----------------------------- partial patch tool -----------------------------
# v2.9.4: 설치 후 일부 값만 바꿔 적용하는 도구를 서버에 남겨 둔다. (사용법: sudo elk-patch --list)
if [[ -f "$SCRIPT_DIR/elk-patch.sh" && -f "$SCRIPT_DIR/proxysg-lib.sh" ]]; then
  install -d -m 755 /usr/local/lib/elk-auto
  install -m 755 "$SCRIPT_DIR/elk-patch.sh" /usr/local/sbin/elk-patch
  install -m 644 "$SCRIPT_DIR/proxysg-lib.sh" /usr/local/lib/elk-auto/proxysg-lib.sh
  [[ -f "$SCRIPT_DIR/elk-tls-lib.sh" ]] && install -m 644 "$SCRIPT_DIR/elk-tls-lib.sh" /usr/local/lib/elk-auto/elk-tls-lib.sh
  if [[ -f "$SCRIPT_DIR/proxysg-log-filter.conf" ]]; then install -m 644 "$SCRIPT_DIR/proxysg-log-filter.conf" /usr/local/lib/elk-auto/proxysg-log-filter.conf; fi
  if [[ -s "$SCRIPT_DIR/custom-pipeline.conf" ]]; then install -m 644 "$SCRIPT_DIR/custom-pipeline.conf" /usr/local/lib/elk-auto/custom-pipeline.conf; else rm -f /usr/local/lib/elk-auto/custom-pipeline.conf; fi
  log "부분 패치 도구 설치: /usr/local/sbin/elk-patch  (예: sudo elk-patch --list)"
fi
# v2.9.38: 서버 정기점검 리포트 + HTML Web Viewer
if [[ -f "$SCRIPT_DIR/elk-report.sh" ]]; then
  install -m 755 "$SCRIPT_DIR/elk-report.sh" /usr/local/sbin/elk-report
  install -d -m 755 "$ELK_REPORT_HTML_DIR"
  log "정기점검 리포트 도구 설치: /usr/local/sbin/elk-report  (HTML: $ELK_REPORT_HTML_FILE)"
fi
if istrue "$ELK_REPORT_WEB_ENABLED"; then
  [[ -f "$SCRIPT_DIR/elk-report-web.py" ]] || die "필수 파일 없음: $SCRIPT_DIR/elk-report-web.py"
  install -d -m 755 /usr/local/lib/elk-auto "$ELK_REPORT_HTML_DIR"
  install -m 755 "$SCRIPT_DIR/elk-report-web.py" /usr/local/lib/elk-auto/elk-report-web.py
  cat >/etc/systemd/system/elk-report-web.service <<EOF_REPORT_WEB
[Unit]
Description=ELK Report Web Viewer
After=network.target elasticsearch.service
Wants=network.target

[Service]
Type=simple
User=root
Group=root
ExecStart=/usr/bin/python3 /usr/local/lib/elk-auto/elk-report-web.py --host ${ELK_REPORT_WEB_HOST} --port ${ELK_REPORT_WEB_PORT} --report /usr/local/sbin/elk-report --html ${ELK_REPORT_HTML_FILE} --env /etc/elk-auto/elk.env
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ReadWritePaths=${ELK_REPORT_HTML_DIR} /var/log /run /tmp

[Install]
WantedBy=multi-user.target
EOF_REPORT_WEB
  systemctl daemon-reload
  log "점검 웹페이지 구성: http://<서버IP>:${ELK_REPORT_WEB_PORT}/  (bind ${ELK_REPORT_WEB_HOST})"
fi

# ----------------------------- snapshots -----------------------------
overall_progress 91 "Snapshot / SLM 구성"
if istrue "$INSTALL_ELASTICSEARCH" && istrue "$SNAPSHOT_REPO_ENABLED"; then
  repo_body="$(jq -n --arg loc "$SNAPSHOT_REPO_PATH" \
    --argjson comp "$(istrue "$SNAPSHOT_COMPRESS" && echo true || echo false)" \
    --argjson ro "$(istrue "$SNAPSHOT_READONLY" && echo true || echo false)" \
    '{type:"fs",settings:{location:$loc,compress:$comp,readonly:$ro}}')"
  resp="$(es_curl PUT "/_snapshot/${SNAPSHOT_REPO_NAME}" "$repo_body")"
  [[ "$(echo "$resp" | jq -r '.acknowledged // false')" == "true" ]] || die "Snapshot repository 생성 실패: $resp"
  log "Snapshot repository 등록: $SNAPSHOT_REPO_NAME"

  if istrue "$SLM_POLICY_ENABLED"; then
    slm_indices_json="$(csv_to_json_array "$SLM_INDICES")"
    slm_body="$(jq -n \
      --arg sched "$SLM_SCHEDULE" --arg name "$SLM_SNAPSHOT_NAME" --arg repo "$SNAPSHOT_REPO_NAME" \
      --argjson indices "$slm_indices_json" \
      --argjson ign "$(istrue "$SLM_IGNORE_UNAVAILABLE" && echo true || echo false)" \
      --argjson gs "$(istrue "$SLM_INCLUDE_GLOBAL_STATE" && echo true || echo false)" \
      --arg exp "$SLM_RETENTION_EXPIRE_AFTER" --arg min "$SLM_RETENTION_MIN_COUNT" --arg max "$SLM_RETENTION_MAX_COUNT" '
      {schedule:$sched,name:$name,repository:$repo,config:{indices:$indices,ignore_unavailable:$ign,include_global_state:$gs},retention:{expire_after:$exp,min_count:($min|tonumber),max_count:($max|tonumber)}}')"
    resp="$(es_curl PUT "/_slm/policy/${SLM_POLICY_NAME}" "$slm_body")"
    [[ "$(echo "$resp" | jq -r '.acknowledged // false')" == "true" ]] || die "SLM policy 생성 실패: $resp"
    log "SLM Policy 적용: $SLM_POLICY_NAME"
  fi
fi

# ----------------------------- services -----------------------------
overall_progress 93 "서비스 Enable/Start"
manage_service() {
  local svc="$1" install_flag="$2"
  istrue "$install_flag" || return 0
  if [[ "$svc" == "logstash" ]]; then
    install -d -o logstash -g logstash -m 0755 "$LOGSTASH_PATH_LOGS"
    chown -R logstash:logstash "$LOGSTASH_PATH_LOGS"
    find "$LOGSTASH_PATH_LOGS" -type d -exec chmod u+rwx,g+rx,o+rx {} + 2>/dev/null || true
    find "$LOGSTASH_PATH_LOGS" -type f -exec chmod u+rw,g+r,o-rwx {} + 2>/dev/null || true
  fi
  if istrue "$ENABLE_SERVICES_ON_BOOT"; then systemctl enable "$svc" >/dev/null; fi
  if istrue "$START_SERVICES_AFTER_INSTALL"; then systemctl restart "$svc"; fi
}

manage_service elasticsearch "$INSTALL_ELASTICSEARCH"
manage_service kibana "$INSTALL_KIBANA"
manage_service logstash "$INSTALL_LOGSTASH"
manage_service vsftpd "$INSTALL_FTP_SERVER"
manage_service nginx "$INSTALL_NGINX"

if istrue "$FILE_INGEST_MANAGER_ENABLED"; then
  systemctl enable elk-log-ingest.timer >/dev/null
  if istrue "$START_SERVICES_AFTER_INSTALL"; then systemctl restart elk-log-ingest.timer; fi
fi
if istrue "$HEALTH_MONITOR_ENABLED"; then
  systemctl enable elk-health-monitor.timer >/dev/null
  if istrue "$START_SERVICES_AFTER_INSTALL"; then systemctl restart elk-health-monitor.timer; fi
fi
if istrue "$ELK_REPORT_WEB_ENABLED"; then
  if istrue "$ENABLE_SERVICES_ON_BOOT"; then systemctl enable elk-report-web.service >/dev/null; fi
  if istrue "$START_SERVICES_AFTER_INSTALL"; then systemctl restart elk-report-web.service; fi
  /usr/local/sbin/elk-report --no-color >/dev/null 2>&1 || true
fi

# ----------------------------- firewall -----------------------------
overall_progress 95 "UFW 방화벽 구성"
# v2.9.4: UFW 규칙 추가는 두 경우에 한다.
#   1) UFW_MANAGE=true                          : ufw 설치 → 규칙 추가 → (UFW_ENABLE_IF_INACTIVE 이면) 활성화  (예전과 같음)
#   2) UFW_MANAGE=false 이지만 UFW 가 "이미 켜져 있고" UFW_ADD_RULES_IF_ACTIVE=true : 설치한 서비스에 필요한 포트만 허용 규칙으로 추가
#      → UFW 를 설치/활성화/비활성화하거나 기본 정책·기존 규칙을 바꾸지 않는다. (켜져 있는 방화벽 때문에 Kibana/FTP 등에 접속이 안 되는 것을 막기 위함)
# 규칙 하나가 실패해도(잘못된 대역 등) 설치는 계속하고 경고만 남긴다.
UFW_RULES_ADDED=0; UFW_RULES_FAILED=0
ufw_allow_list() {
  local csv="$1" port="$2" proto="${3:-tcp}" what="${4:-}" item
  if [[ -z "${csv//[[:space:]]/}" ]]; then warn "UFW 허용 대역이 비어 있어 ${what:+$what }${port}/${proto} 규칙을 추가하지 않았습니다. (해당 서비스에 외부에서 접속할 수 없습니다)"; return 0; fi
  local -a arr; IFS=',' read -ra arr <<< "$csv"
  for item in "${arr[@]}"; do
    item="$(echo "$item" | xargs)"
    [[ -n "$item" ]] || continue
    if [[ "${item,,}" == "any" || "${item,,}" == "anywhere" ]]; then
      if LC_ALL=C ufw allow to any port "$port" proto "$proto" >/dev/null 2>&1; then UFW_RULES_ADDED=$((UFW_RULES_ADDED+1)); log "UFW 허용: 모든 주소 → ${what:+$what }${port}/${proto}"; else UFW_RULES_FAILED=$((UFW_RULES_FAILED+1)); warn "UFW 규칙 추가 실패: any → ${port}/${proto}"; fi
    elif LC_ALL=C ufw allow from "$item" to any port "$port" proto "$proto" >/dev/null 2>&1; then
      UFW_RULES_ADDED=$((UFW_RULES_ADDED+1)); log "UFW 허용: ${item} → ${what:+$what }${port}/${proto}"
    else
      UFW_RULES_FAILED=$((UFW_RULES_FAILED+1)); warn "UFW 규칙 추가 실패(허용 대역 형식을 확인하세요): ${item} → ${port}/${proto}"
    fi
  done
  return 0
}
ufw_apply_rules() {
  local item
  if istrue "$INSTALL_NGINX"; then
    ufw_allow_list "$UFW_NGINX_ALLOWED_CIDRS" "$NGINX_HTTP_PORT" tcp "Nginx HTTP"
    ufw_allow_list "$UFW_NGINX_ALLOWED_CIDRS" "$NGINX_HTTPS_PORT" tcp "Nginx HTTPS"
  else
    ufw_allow_list "$UFW_KIBANA_ALLOWED_CIDRS" "$KIBANA_SERVER_PORT" tcp "Kibana"
  fi
  ufw_allow_list "$UFW_ELASTICSEARCH_ALLOWED_CIDRS" "$ES_HTTP_PORT" tcp "Elasticsearch"
  if istrue "$LS_TCP_ENABLED"; then ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_TCP_PORT" tcp "Logstash TCP"; fi
  if istrue "$LS_UDP_ENABLED"; then ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_UDP_PORT" udp "Logstash UDP"; fi
  if istrue "$LS_SYSLOG_ENABLED"; then
    ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_SYSLOG_PORT" tcp "Logstash Syslog"
    ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_SYSLOG_PORT" udp "Logstash Syslog"
  fi
  if istrue "$LS_BEATS_ENABLED"; then ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_BEATS_PORT" tcp "Logstash Beats"; fi
  if istrue "$LS_HTTP_ENABLED"; then ufw_allow_list "$UFW_LOGSTASH_ALLOWED_CIDRS" "$LS_HTTP_PORT" tcp "Logstash HTTP"; fi
  if istrue "$ELK_REPORT_WEB_ENABLED" && [[ "$ELK_REPORT_WEB_HOST" != "127.0.0.1" && "$ELK_REPORT_WEB_HOST" != "localhost" ]]; then
    ufw_allow_list "$UFW_REPORT_ALLOWED_CIDRS" "$ELK_REPORT_WEB_PORT" tcp "ELK Report Web"
  fi
  if istrue "$INSTALL_FTP_SERVER"; then
    ufw_allow_list "$UFW_FTP_ALLOWED_CIDRS" "$FTP_LISTEN_PORT" tcp "FTP"
    if istrue "$FTP_PASV_ENABLE" && [[ "$FTP_PASV_MIN_PORT" != "$FTP_PASV_MAX_PORT" ]]; then
      ufw_allow_list "$UFW_FTP_ALLOWED_CIDRS" "${FTP_PASV_MIN_PORT}:${FTP_PASV_MAX_PORT}" tcp "FTP 패시브"
    elif istrue "$FTP_PASV_ENABLE"; then
      ufw_allow_list "$UFW_FTP_ALLOWED_CIDRS" "$FTP_PASV_MIN_PORT" tcp "FTP 패시브"
    fi
  fi
  if (( UFW_RULES_FAILED > 0 )); then warn "UFW 허용 규칙: ${UFW_RULES_ADDED}개 추가, ${UFW_RULES_FAILED}개 실패"; else log "UFW 허용 규칙 ${UFW_RULES_ADDED}개 적용 완료"; fi
}
ufw_is_active() { command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -q '^Status: active'; }

if istrue "$UFW_MANAGE"; then
  apt_install_progress "UFW" ufw
  ufw_apply_rules
  if istrue "$UFW_ENABLE_IF_INACTIVE" && LC_ALL=C ufw status | grep -q 'Status: inactive'; then
    ufw --force enable
  fi
elif istrue "$UFW_ADD_RULES_IF_ACTIVE" && ufw_is_active; then
  log "UFW가 이미 켜져 있습니다. (UFW_MANAGE=false) 설치한 서비스에 필요한 포트만 허용 규칙으로 추가합니다. UFW의 활성 상태·기본 정책·기존 규칙은 바꾸지 않습니다."
  ufw_apply_rules
elif ! istrue "$UFW_ADD_RULES_IF_ACTIVE"; then
  log "UFW 규칙을 건드리지 않습니다. (UFW_MANAGE=false, UFW_ADD_RULES_IF_ACTIVE=false) UFW를 쓰는 서버라면 필요한 포트를 직접 허용하세요."
elif command -v ufw >/dev/null 2>&1; then
  log "UFW가 꺼져 있어 방화벽 규칙을 추가하지 않습니다. (UFW_MANAGE=false)"
else
  log "UFW가 설치되어 있지 않아 방화벽 규칙을 추가하지 않습니다. (UFW_MANAGE=false)"
fi

# ----------------------------- health & data view -----------------------------
overall_progress 97 "서비스 Health Check / Data View 확인"
if istrue "$START_SERVICES_AFTER_INSTALL"; then
  if istrue "$INSTALL_ELASTICSEARCH"; then
    if ! wait_for_http_code "$ES_LOCAL_URL" "$ES_CA" '200|401'; then
      journalctl -u elasticsearch -n 120 --no-pager || true
      es_tls_diagnostics
      die "최종 Elasticsearch Health Check 실패"
    fi
  fi

  if istrue "$INSTALL_KIBANA"; then
    KIBANA_LOCAL_URL="http://127.0.0.1:${KIBANA_SERVER_PORT}"
    if ! wait_for_http_code "$KIBANA_LOCAL_URL/api/status" "" '200|302|401'; then
      journalctl -u kibana -n 120 --no-pager || true
      die "Kibana Health Check 실패"
    fi
    log "Kibana 응답 확인"

    # Keep Elasticsearch @timestamp in UTC, but display dates/times using the
    # OneClick ELK TIMEZONE setting. ELFF localtime is interpreted in the configured TIMEZONE; ELFF date+time is interpreted as UTC.
    if istrue "$ES_SECURITY_ENABLED"; then
      _tz_body="$(jq -n --arg tz "$TIMEZONE" '{changes:{"dateFormat:tz":$tz}}')"
      _tz_out="$(curl -sS -w '\n%{http_code}' -u "${ELASTIC_USERNAME}:${ELASTIC_PASSWORD}"         -H 'kbn-xsrf: true' -H 'Content-Type: application/json'         -X POST "${KIBANA_LOCAL_URL}/api/kibana/settings" -d "$_tz_body" || true)"
      _tz_code="$(echo "$_tz_out" | tail -n1)"
      if [[ "$_tz_code" =~ ^2[0-9][0-9]$ ]]; then
        log "Kibana 표시 Timezone 동기화: $TIMEZONE (localtime=현지시각, date+time=UTC → 화면은 공통 $TIMEZONE)"
      else
        warn "Kibana 표시 Timezone 자동 설정 실패: HTTP=${_tz_code}. @timestamp는 UTC로 정상 저장되며 Kibana Advanced Settings > dateFormat:tz에서 '$TIMEZONE'으로 수동 지정할 수 있습니다."
      fi
    fi

    if istrue "$KIBANA_CREATE_DATA_VIEW" && istrue "$ES_SECURITY_ENABLED"; then
      create_data_view() {
        local _name="$1" _title="$2" _body _out _code
        _body="$(jq -n --arg title "$_title" --arg name "$_name" --arg tf "$KIBANA_DATA_VIEW_TIME_FIELD" --argjson allow "$(istrue "$KIBANA_DATA_VIEW_ALLOW_NO_INDEX" && echo true || echo false)" '{data_view:{title:$title,name:$name,timeFieldName:$tf,allowNoIndex:$allow},override:true}')"
        _out="$(curl -sS -w '\n%{http_code}' -u "${ELASTIC_USERNAME}:${ELASTIC_PASSWORD}" -H 'kbn-xsrf: true' -H 'Content-Type: application/json' -X POST "$KIBANA_LOCAL_URL/api/data_views/data_view" -d "$_body" || true)"
        _code="$(echo "$_out" | tail -n1)"
        if [[ "$_code" == "200" ]]; then log "Kibana Data View 생성/갱신: $_name ($_title)"; else warn "Kibana Data View 자동 생성 실패: $_name HTTP=$_code"; fi
      }
      if istrue "$PROXYSG_FLOW_ENABLED"; then
        create_data_view "$PROXYSG_MAIN_DATA_VIEW_NAME" "${PROXYSG_MAIN_INDEX_PREFIX}-*"
        create_data_view "$PROXYSG_SSL_DATA_VIEW_NAME" "${PROXYSG_SSL_INDEX_PREFIX}-*"
        if istrue "$PROXYSG_CLOUD_ENABLED"; then create_data_view "$PROXYSG_CLOUD_DATA_VIEW_NAME" "${PROXYSG_CLOUD_INDEX_PREFIX}-*"; fi

      else
        create_data_view "$KIBANA_DATA_VIEW_NAME" "$INDEX_MATCH_PATTERN"
      fi
    fi

    # ---------------- ProxySG MAIN + SSL + Cloud dashboards ----------------
    if istrue "$KIBANA_CREATE_PROXYSG_DASHBOARD" && istrue "$PROXYSG_FLOW_ENABLED" && istrue "$ES_SECURITY_ENABLED"; then
      _dash_main="${PROXYSG_MAIN_INDEX_PREFIX}-*"
      _dash_ssl="${PROXYSG_SSL_INDEX_PREFIX}-*"
      _dash_cloud="${PROXYSG_CLOUD_INDEX_PREFIX}-*"
      _dash_all="${_dash_main},${_dash_ssl}"
      if istrue "$PROXYSG_CLOUD_ENABLED"; then
        _dash_all="${_dash_all},${_dash_cloud}"
      fi
      _dash_scope_name="all"
      _dash_scope_index="$_dash_all"
      _dash_id="elk-auto-proxysg-main-ssl"
      _dash_created=()
      _dash_titles=()
      _dash_panel=0

      kibana_so_put() {
        local _type="$1" _id="$2" _body="$3" _out _code
        _out="$(curl -sS -w '\n%{http_code}' -u "${ELASTIC_USERNAME}:${ELASTIC_PASSWORD}" \
          -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
          -X POST "${KIBANA_LOCAL_URL}/api/saved_objects/${_type}/${_id}?overwrite=true" -d "$_body" || true)"
        _code="$(echo "$_out" | tail -n1)"
        [[ "$_code" == "200" ]] || { warn "Kibana Saved Object 생성 실패: ${_type}/${_id} HTTP=${_code}"; return 1; }
        return 0
      }

      resolve_dash_field() {
        local _index="$1" _base="$2" _resp _kw _detected _mapping_type
        _kw="${_base}.keyword"
        _resp="$(es_curl GET "/${_index}/_field_caps?fields=${_base},${_kw}" 2>/dev/null || true)"
        _detected="$(jq -r --arg b "$_base" --arg k "$_kw" '
          def agg($n):
            if (.fields[$n] // null) == null then false
            else any(.fields[$n][]; .aggregatable == true) end;
          if agg($k) then $k
          elif agg($b) then $b
          else "" end
        ' <<<"$_resp" 2>/dev/null | head -n1 || true)"
        if [[ -n "$_detected" ]]; then
          printf '%s\n' "$_detected"
          return 0
        fi

        # FIRST_INSTALL_DYNAMIC_MAPPING_FALLBACK:
        # During initial installation there may be ZERO matching indices and
        # therefore no _field_caps. The original code then generated a static
        # '데이터 없음' Vega spec, which remained frozen even after ingestion.
        # The default ProxySG ELFF parser emits *strings* for all term fields
        # (numeric conversion is limited to time_taken/sc_bytes/cs_bytes).
        # Elasticsearch dynamically maps such strings as text+keyword.
        # Build a working Vega spec now; it will show actual data as soon as
        # the first real indices/logs arrive (without --full reinstall).
        # Prefer explicitly configured aggregation-capable mappings, if any.
        if [[ -n "${INDEX_MAPPING_FILE:-}" && -r "$INDEX_MAPPING_FILE" ]]; then
          _mapping_type="$(jq -r --arg b "$_base" '
            .properties[$b] as $m
            | if ($m|type)!="object" then ""
              elif $m.type=="keyword" or $m.type=="ip" or
                   $m.type=="integer" or $m.type=="long" or $m.type=="short" or
                   $m.type=="byte" or $m.type=="double" or $m.type=="float" or
                   $m.type=="scaled_float" or $m.type=="boolean" then "base"
              elif $m.fields.keyword.type=="keyword" then "keyword"
              else "" end
          ' "$INDEX_MAPPING_FILE" 2>/dev/null || true)"
          case "$_mapping_type" in
            base) printf '%s\n' "$_base"; return 0 ;;
            keyword) printf '%s\n' "$_kw"; return 0 ;;
          esac
        fi
        printf '%s\n' "$_kw"
      }
      dash_widget_def() {
        local _id="$1"
        DW_INDEX="${_dash_scope_index:-$_dash_all}"; DW_KIND="terms_bar"; DW_FIELD_BASE=""; DW_FIELD=""; DW_TITLE=""; DW_NOTE=""
        case "$_id" in
          requests_total)      DW_TITLE="전체 요청"; DW_KIND="metric_count" ;;
          traffic_total)       DW_TITLE="전체 트래픽"; DW_KIND="metric_bytes" ;;
          response_avg)        DW_TITLE="응답시간 Avg · P95"; DW_KIND="metric_latency" ;;
          error_requests)      DW_TITLE="HTTP 오류율"; DW_KIND="metric_error_rate"; DW_FIELD_BASE="sc_status" ;;
          requests_timeline)   DW_TITLE="요청 · 오류 추이"; DW_KIND="time_requests_errors"; DW_FIELD_BASE="sc_status" ;;
          user_agent_top)      DW_TITLE="User Agent 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="cs_user_agent" ;;
          server_ip_top)       DW_TITLE="Top Server IP"; DW_KIND="terms_bar"; DW_FIELD_BASE="s_ip" ;;
          status_top)          DW_TITLE="HTTP 상태코드 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="sc_status" ;;
          client_ip_top)       DW_TITLE="Top Client IP"; DW_FIELD_BASE="c_ip" ;;
          username_top)        DW_TITLE="Top 사용자"; DW_FIELD_BASE="cs_username" ;;
          host_top)            DW_TITLE="Top 목적지 Host"; DW_FIELD_BASE="cs_host" ;;
          category_top)        DW_TITLE="Top 카테고리"; DW_FIELD_BASE="cs_categories" ;;
          filter_result_top)   DW_TITLE="필터 결과 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="sc_filter_result" ;;
          action_top)          DW_TITLE="Proxy Action 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="s_action" ;;
          method_top)          DW_TITLE="HTTP Method 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="cs_method" ;;
          application_top)     DW_TITLE="Top Application"; DW_FIELD_BASE="x_bluecoat_application_name" ;;
          threat_risk_top)     DW_TITLE="Threat Risk 분포"; DW_KIND="terms_donut"; DW_FIELD_BASE="cs_threat_risk" ;;
          threat_id_top)       DW_TITLE="Top Threat ID"; DW_FIELD_BASE="cs_threat_id" ;;
          ssl_cert_errors)     DW_TITLE="SSL 인증서 오류"; DW_KIND="terms_bar_nonempty"; DW_FIELD_BASE="x_rs_certificate_observed_errors" ;;
          ssl_cipher_strength) DW_TITLE="SSL Cipher Strength"; DW_KIND="terms_donut"; DW_FIELD_BASE="x_rs_connection_negotiated_cipher_strength" ;;
          *) return 1 ;;
        esac
      }

      dash_vega_spec() {
        local _kind="$1" _index="$2" _field="$3" _title="$4" _note="${5:-}"
        case "$_kind" in
          empty)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"values":[{"msg":"${_note}"}]},"layer":[{"mark":{"type":"text","fontSize":28,"fontWeight":"bold","color":"#94A3B8","dy":-10},"encoding":{"text":{"value":"데이터 없음"}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dy":24},"encoding":{"text":{"field":"msg","type":"nominal"}}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          metric_count)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"m":{"filters":{"filters":[{"match_all":{}}],"keyed":false}}}}},"format":{"property":"aggregations.m.buckets"}},"layer":[{"mark":{"type":"text","fontSize":30,"fontWeight":"bold","color":"#0F766E","dy":-8},"encoding":{"text":{"field":"doc_count","type":"quantitative","format":","}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dy":25},"encoding":{"text":{"value":"선택 기간 요청 건수"}}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          metric_bytes)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"m":{"filters":{"filters":[{"match_all":{}}],"keyed":false},"aggs":{"sc":{"sum":{"field":"sc_bytes"}},"cs":{"sum":{"field":"cs_bytes"}}}}}}},"format":{"property":"aggregations.m.buckets"}},"transform":[{"calculate":"datum.sc.value + datum.cs.value","as":"bytes"}],"layer":[{"mark":{"type":"text","fontSize":30,"fontWeight":"bold","color":"#0284C7","dy":-8},"encoding":{"text":{"field":"bytes","type":"quantitative","format":".3s"}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dy":25},"encoding":{"text":{"value":"Response + Request Bytes"}}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          metric_latency)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"m":{"filters":{"filters":[{"match_all":{}}],"keyed":false},"aggs":{"avg":{"avg":{"field":"time_taken"}},"p95":{"percentiles":{"field":"time_taken","percents":[95]}}}}}}},"format":{"property":"aggregations.m.buckets"}},"transform":[{"calculate":"isValid(datum.avg.value) ? datum.avg.value : 0","as":"avg_ms"},{"calculate":"isValid(datum.p95.values['95.0']) ? datum.p95.values['95.0'] : 0","as":"p95_ms"},{"calculate":"'P95 ' + format(datum.p95_ms,'.1f') + ' ms'","as":"p95_label"}],"layer":[{"mark":{"type":"text","fontSize":29,"fontWeight":"bold","color":"#7C3AED","dy":-10},"encoding":{"text":{"field":"avg_ms","type":"quantitative","format":".1f"}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dx":42,"dy":-10},"encoding":{"text":{"value":"ms"}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dy":24},"encoding":{"text":{"field":"p95_label","type":"nominal"}}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          metric_error_rate)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"m":{"filters":{"filters":[{"match_all":{}},{"regexp":{"${_field}":"[45][0-9][0-9]"}}],"keyed":false}}}}},"format":{"property":"aggregations.m.buckets"}},"transform":[{"calculate":"toNumber(datum.key)==0 ? datum.doc_count : 0","as":"all_n"},{"calculate":"toNumber(datum.key)==1 ? datum.doc_count : 0","as":"err_n"},{"joinaggregate":[{"op":"sum","field":"all_n","as":"all_total"},{"op":"sum","field":"err_n","as":"err_total"}]},{"filter":"toNumber(datum.key)==0"},{"calculate":"datum.all_total>0 ? datum.err_total/datum.all_total*100 : 0","as":"rate"},{"calculate":"format(datum.rate,'.2f') + '%'","as":"rate_label"},{"calculate":"format(datum.err_total,',') + '건 오류'","as":"err_label"}],"layer":[{"mark":{"type":"text","fontSize":30,"fontWeight":"bold","color":"#DC2626","dy":-9},"encoding":{"text":{"field":"rate_label","type":"nominal"}}},{"mark":{"type":"text","fontSize":9.5,"color":"#64748B","dy":24},"encoding":{"text":{"field":"err_label","type":"nominal"}}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          time_requests_errors)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"t":{"date_histogram":{"field":"@timestamp","fixed_interval":"1h","extended_bounds":{"min":{"%timefilter%":"min"},"max":{"%timefilter%":"max"}},"min_doc_count":0},"aggs":{"errors":{"filter":{"regexp":{"${_field}":"[45][0-9][0-9]"}}}}}}}},"format":{"property":"aggregations.t.buckets"}},"layer":[{"mark":{"type":"area","color":"#14B8A6","opacity":0.16,"line":{"color":"#14B8A6","strokeWidth":2}},"encoding":{"x":{"field":"key","type":"temporal","title":null,"axis":{"grid":false,"labelColor":"#64748B"}},"y":{"field":"doc_count","type":"quantitative","title":"요청","axis":{"gridColor":"#EEF2F7","labelColor":"#64748B"}},"tooltip":[{"field":"key_as_string","type":"nominal","title":"시각"},{"field":"doc_count","type":"quantitative","title":"전체 요청","format":","}]}},{"mark":{"type":"line","color":"#EF4444","strokeWidth":2.2,"point":{"filled":true,"size":22}},"encoding":{"x":{"field":"key","type":"temporal"},"y":{"field":"errors.doc_count","type":"quantitative"},"tooltip":[{"field":"errors.doc_count","type":"quantitative","title":"HTTP 오류","format":","}]}}],"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          terms_donut)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"top":{"terms":{"field":"${_field}","size":8,"missing":"(없음)"}}}}},"format":{"property":"aggregations.top.buckets"}},"mark":{"type":"arc","innerRadius":36,"outerRadius":62,"cornerRadius":3,"padAngle":0.02},"encoding":{"theta":{"field":"doc_count","type":"quantitative"},"color":{"field":"key","type":"nominal","scale":{"scheme":"tableau10"},"legend":{"title":null,"orient":"right","labelLimit":95}},"tooltip":[{"field":"key","type":"nominal","title":"값"},{"field":"doc_count","type":"quantitative","title":"건수","format":","}]},"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          terms_bar_nonempty)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"top":{"terms":{"field":"${_field}","size":10}}}}},"format":{"property":"aggregations.top.buckets"}},"transform":[{"filter":"datum.key != '-' && datum.key != 'none' && datum.key != 'unavailable' && datum.key != ''"}],"mark":{"type":"bar","color":"#F97316","cornerRadiusEnd":5},"encoding":{"y":{"field":"key","type":"nominal","sort":"-x","title":null,"axis":{"labelLimit":120,"labelColor":"#475569"}},"x":{"field":"doc_count","type":"quantitative","title":"건수","axis":{"gridColor":"#EEF2F7","labelColor":"#64748B"}},"tooltip":[{"field":"key","type":"nominal","title":"값"},{"field":"doc_count","type":"quantitative","title":"건수","format":","}]},"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
          terms_bar)
            cat <<EOF_VEGA
{"\$schema":"https://vega.github.io/schema/vega-lite/v6.json","data":{"url":{"%context%":true,"%timefield%":"@timestamp","index":"${_index}","body":{"size":0,"aggs":{"top":{"terms":{"field":"${_field}","size":10,"missing":"(없음)"}}}}},"format":{"property":"aggregations.top.buckets"}},"mark":{"type":"bar","color":"#14B8A6","cornerRadiusEnd":5},"encoding":{"y":{"field":"key","type":"nominal","sort":"-x","title":null,"axis":{"labelLimit":120,"labelColor":"#475569"}},"x":{"field":"doc_count","type":"quantitative","title":"건수","axis":{"gridColor":"#EEF2F7","labelColor":"#64748B"}},"tooltip":[{"field":"key","type":"nominal","title":"값"},{"field":"doc_count","type":"quantitative","title":"건수","format":","}]},"config":{"view":{"stroke":null},"background":"#FFFFFF"}}
EOF_VEGA
            ;;
        esac
      }

      create_dash_widget() {
        local _wid="$1" _spec _vis_state _attrs _body _soid
        dash_widget_def "$_wid" || return 1

        # Terms/상태코드 관련 필드는 실제 mapping을 확인해 aggregatable field를 자동 선택.
        if [[ -n "$DW_FIELD_BASE" ]]; then
          DW_FIELD="$(resolve_dash_field "$DW_INDEX" "$DW_FIELD_BASE")"
          if [[ -z "$DW_FIELD" ]]; then
            DW_KIND="empty"
            DW_NOTE="${DW_FIELD_BASE} 필드가 아직 없거나 집계할 수 없습니다."
            log "Kibana Dashboard 위젯 정보: $DW_TITLE → 사용 가능한 필드 없음 (${DW_FIELD_BASE})"
          fi
        fi

        _spec="$(dash_vega_spec "$DW_KIND" "$DW_INDEX" "$DW_FIELD" "$DW_TITLE" "$DW_NOTE")"
        _soid="elk-auto-proxysg-${_dash_scope_name}-${_wid}"
        _vis_state="$(jq -cn --arg t "$DW_TITLE" --arg s "$_spec" '{title:$t,type:"vega",params:{spec:$s,enableExternalUrls:false},aggs:[]}')"
        _attrs="$(jq -cn --arg t "$DW_TITLE" --arg vs "$_vis_state" \
          '{title:$t,description:"ELK Auto Installer · ProxySG Traffic & Security",visState:$vs,uiStateJSON:"{}",version:1,kibanaSavedObjectMeta:{searchSourceJSON:"{}"}}')"
        _body="$(jq -cn --argjson a "$_attrs" '{attributes:$a,references:[]}')"
        if kibana_so_put visualization "$_soid" "$_body"; then
          _dash_created+=("$_soid"); _dash_titles+=("$DW_TITLE")
          log "Kibana Dashboard 위젯 생성: $DW_TITLE"
        fi
      }

      create_proxy_dashboard_scope() {
        local _scope_name="$1" _scope_index="$2" _scope_id="$3" _scope_title="$4" _scope_desc="$5"
        local _wid _i _soid _panels _refs _w _h _x _y _dash_attrs _dash_body

        _dash_scope_name="$_scope_name"
        _dash_scope_index="$_scope_index"
        _dash_id="$_scope_id"
        _dash_created=()
        _dash_titles=()
        _dash_panel=0

        IFS=',' read -ra _dash_selected <<<"$KIBANA_PROXYSG_DASHBOARD_WIDGETS"
        for _wid in "${_dash_selected[@]}"; do
          _wid="${_wid//[[:space:]]/}"
          [[ -n "$_wid" ]] && create_dash_widget "$_wid" || true
        done

        if (( ${#_dash_created[@]} > 0 )); then
          _panels='[]'; _refs='[]'
          for _i in "${!_dash_created[@]}"; do
            _soid="${_dash_created[_i]}"
            # Compact layout: 5 columns x 4 rows (20 widgets)
            _w=9
            _h=7
            _x=$(( (_i % 5) * 9 ))
            _y=$(( (_i / 5) * 7 ))
            _panels="$(jq -c --arg i "$_i" --arg x "$_x" --arg y "$_y" --arg w "$_w" --arg h "$_h" \
              '. + [{version:"9.0.0",type:"visualization",gridData:{x:($x|tonumber),y:($y|tonumber),w:($w|tonumber),h:($h|tonumber),i:$i},panelIndex:$i,embeddableConfig:{},panelRefName:("panel_"+$i)}]' <<<"$_panels")"
            _refs="$(jq -c --arg i "$_i" --arg id "$_soid" \
              '. + [{name:("panel_"+$i),type:"visualization",id:$id}]' <<<"$_refs")"
          done
          _dash_attrs="$(jq -cn --arg t "$_scope_title" --arg d "$_scope_desc" --arg p "$_panels" \
            '{title:$t,description:$d,hits:0,panelsJSON:$p,optionsJSON:"{\"useMargins\":true,\"syncColors\":false,\"syncCursor\":true,\"syncTooltips\":true,\"hidePanelTitles\":false}",version:1,timeRestore:false,kibanaSavedObjectMeta:{searchSourceJSON:"{}"}}')"
          _dash_body="$(jq -cn --argjson a "$_dash_attrs" --argjson r "$_refs" '{attributes:$a,references:$r}')"
          if kibana_so_put dashboard "$_dash_id" "$_dash_body"; then
            log "Kibana Dashboard 생성/갱신: $_scope_title (${#_dash_created[@]}개 위젯 · index=$_scope_index)"
          fi
        else
          warn "Dashboard 위젯을 생성하지 못해 $_scope_title 생성을 건너뜁니다."
        fi
      }

      # 통합 Dashboard: MAIN + SSL + (Cloud enabled 시) Cloud
      _all_title="$KIBANA_PROXYSG_DASHBOARD_TITLE"
      if istrue "$PROXYSG_CLOUD_ENABLED"; then
        _all_title="${KIBANA_PROXYSG_DASHBOARD_TITLE} · MAIN + SSL + Cloud"
      else
        _all_title="${KIBANA_PROXYSG_DASHBOARD_TITLE} · MAIN + SSL"
      fi
      create_proxy_dashboard_scope \
        "all" "$_dash_all" "elk-auto-proxysg-main-ssl" "$_all_title" \
        "ELK Auto Installer · ProxySG 통합 트래픽 · 성능 · 보안 운영 대시보드"

      # 개별 Dashboard: 같은 위젯을 로그 타입별 index에만 적용.
      create_proxy_dashboard_scope \
        "main" "$_dash_main" "elk-auto-proxysg-main" "${KIBANA_PROXYSG_DASHBOARD_TITLE} · MAIN" \
        "ELK Auto Installer · ProxySG MAIN 로그 전용 대시보드"

      create_proxy_dashboard_scope \
        "ssl" "$_dash_ssl" "elk-auto-proxysg-ssl" "${KIBANA_PROXYSG_DASHBOARD_TITLE} · SSL" \
        "ELK Auto Installer · ProxySG SSL 로그 전용 대시보드"

      if istrue "$PROXYSG_CLOUD_ENABLED"; then
        create_proxy_dashboard_scope \
          "cloud" "$_dash_cloud" "elk-auto-proxysg-cloud" "${KIBANA_PROXYSG_DASHBOARD_TITLE} · Cloud" \
          "ELK Auto Installer · ProxySG Cloud 로그 전용 대시보드"
      fi

    fi
  fi

  if istrue "$INSTALL_LOGSTASH"; then
    elapsed=0
    while (( elapsed < WAIT_TIMEOUT_SECONDS )); do
      if systemctl is-active --quiet logstash && nc -z 127.0.0.1 "$LOGSTASH_API_PORT" 2>/dev/null; then break; fi
      sleep 3; elapsed=$((elapsed+3))
    done
    systemctl is-active --quiet logstash || { journalctl -u logstash -n 160 --no-pager || true; die "Logstash 서비스 시작 실패"; }
    log "Logstash 서비스 정상"
  fi
  if istrue "$INSTALL_NGINX"; then
    systemctl is-active --quiet nginx || { journalctl -u nginx -n 120 --no-pager || true; die "Nginx 서비스 시작 실패"; }
    nginx -t >/dev/null 2>&1 || die "Nginx 최종 문법 검사 실패"
    log "Nginx 서비스 정상"
  fi
  if istrue "$INSTALL_FTP_SERVER"; then
    systemctl is-active --quiet vsftpd || { journalctl -u vsftpd -n 120 --no-pager || true; die "FTP(vsftpd) 서비스 시작 실패"; }
    nc -z 127.0.0.1 "$FTP_LISTEN_PORT" 2>/dev/null || warn "vsftpd는 실행 중이나 localhost:${FTP_LISTEN_PORT} 포트 확인에 실패했습니다. FTP_LISTEN_ADDRESS를 확인하십시오."
    log "FTP(vsftpd) 서비스 정상"
  fi
fi

# ----------------------------- optional test event -----------------------------
if istrue "$CREATE_TEST_EVENT" && istrue "$LS_TCP_ENABLED" && istrue "$START_SERVICES_AFTER_INSTALL"; then
  log "TCP 테스트 이벤트 전송: 127.0.0.1:${LS_TCP_PORT}"
  printf '%s\n' "$TEST_EVENT_MESSAGE" | nc -w 2 127.0.0.1 "$LS_TCP_PORT" || warn "테스트 이벤트 전송 실패"
fi

# ----------------------------- post install -----------------------------
if [[ -n "$POST_INSTALL_SCRIPT" ]]; then
  [[ -f "$POST_INSTALL_SCRIPT" ]] || die "POST_INSTALL_SCRIPT 없음: $POST_INSTALL_SCRIPT"
  log "Post-install script 실행: $POST_INSTALL_SCRIPT"
  bash "$POST_INSTALL_SCRIPT"
fi

# ----------------------------- mandatory final verification -----------------------------
log "최종 설치 성공 조건 검증 시작"
security_component_packages all verify
for entry in "elasticsearch:$INSTALL_ELASTICSEARCH" "kibana:$INSTALL_KIBANA" "logstash:$INSTALL_LOGSTASH" "nginx:$INSTALL_NGINX" "$FTP_PACKAGE:$INSTALL_FTP_SERVER"; do
  pkg="${entry%%:*}"; flag="${entry#*:}"
  if istrue "$flag"; then verify_package_installed "$pkg"; fi
done
if istrue "$START_SERVICES_AFTER_INSTALL"; then
  for entry in "elasticsearch:$INSTALL_ELASTICSEARCH" "kibana:$INSTALL_KIBANA" "logstash:$INSTALL_LOGSTASH" "nginx:$INSTALL_NGINX" "vsftpd:$INSTALL_FTP_SERVER"; do
    svc="${entry%%:*}"; flag="${entry#*:}"
    if istrue "$flag"; then
      systemctl is-active --quiet "$svc" || die "최종 검증 실패: $svc 서비스가 active가 아닙니다."
    fi
  done
  if istrue "$INSTALL_ELASTICSEARCH"; then
    if istrue "$ES_SECURITY_ENABLED"; then
      require_es_auth_transport
      wait_for_es_auth "$ELASTIC_PASSWORD" 60 || die "최종 Elasticsearch 관리자 인증 실패 (HTTP=${ES_AUTH_LAST_CODE:-unknown})"
    fi
    es_info="$(es_curl GET /)" || die "최종 Elasticsearch API 조회 실패"
    jq -e '.version.number | type == "string"' >/dev/null <<<"$es_info" || die "최종 Elasticsearch API 응답 검증 실패"
    tpl_info="$(es_curl GET "/_index_template/$INDEX_TEMPLATE_NAME")" || die "최종 Index Template 조회 실패"
    actual_mode="$(jq -r '.index_templates[0].index_template.template.settings // {} | .["index.mode"] // .index.mode // empty' <<<"$tpl_info")"
    [[ "$actual_mode" == "$ES_INDEX_MODE" ]] || die "최종 DB 종류 불일치: 요청=$ES_INDEX_MODE 실제=${actual_mode:-미확인}"
    log "최종 Elasticsearch API 및 DB 종류 확인: $actual_mode"
  fi
else
  log "START_SERVICES_AFTER_INSTALL=false: 패키지 설치 검증 완료, 실행 상태 검증은 설정에 따라 생략"
fi

# ----------------------------- result -----------------------------
overall_progress 100 "설치 구성 완료"
server_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
[[ -n "$server_ip" ]] || server_ip="SERVER_IP"

cat <<RESULT

===============================================================================
 ✔ ELK 설치 완료
===============================================================================
 Hostname              : $(hostname)
 Elasticsearch         : $(systemctl is-active elasticsearch 2>/dev/null || echo n/a)
 Kibana                : $(systemctl is-active kibana 2>/dev/null || echo n/a)
 Logstash              : $(systemctl is-active logstash 2>/dev/null || echo n/a)
 Nginx                 : $(systemctl is-active nginx 2>/dev/null || echo n/a)
 FTP(vsftpd)           : $(systemctl is-active vsftpd 2>/dev/null || echo n/a)

 Elasticsearch URL     : ${ES_LOCAL_URL}
 Kibana Login          : $(istrue "$KIBANA_LOGIN_ENABLED" && echo "사용(로그인 필요)" || echo "비활성(읽기 전용 익명 접속)")
 Kibana URL            : $(istrue "$INSTALL_NGINX" && echo "https://${server_ip}:${NGINX_HTTPS_PORT}" || echo "http://${server_ip}:${KIBANA_SERVER_PORT}")
 Index Mode            : ${INDEX_MODE}
 DB Storage Mode       : ${ES_INDEX_MODE}
 Component CVE check   : ${SECURITY_COMPONENT_RESULT}
 Component CVE report  : ${SECURITY_COMPONENT_FILE}
                       : sudo elk-report --only os --no-html
 Index Prefix          : ${INDEX_PREFIX}
 Index Template        : ${INDEX_TEMPLATE_NAME}
 Index Patterns        : ${INDEX_TEMPLATE_PATTERNS}
 ILM Policy            : ${ILM_POLICY_NAME}
 ILM Delete Age        : ${ILM_DELETE_MIN_AGE}
 Elasticsearch Data    : ${ES_PATH_DATA}
 Logstash Pipeline     : ${LOGSTASH_PIPELINE_FILE}
 FTP Server            : ${INSTALL_FTP_SERVER}
 FTP Upload            : ${FTP_USER}@${server_ip}:${FTP_LISTEN_PORT} -> ${FTP_UPLOAD_DIR}
 FTP Passive Ports     : ${FTP_PASV_MIN_PORT}-${FTP_PASV_MAX_PORT}
 FTP TLS               : ${FTP_TLS_ENABLED}
 ProxySG Flow         : ${PROXYSG_FLOW_ENABLED}
 File Ingest Manager   : ${FILE_INGEST_MANAGER_ENABLED}
 File Source(s)        : ${FILE_INGEST_SOURCE_DIRS}
 File Backup           : ${FILE_INGEST_BACKUP_DIR}
 Health Monitor        : ${HEALTH_MONITOR_ENABLED}
 Secrets File          : ${SECRETS_FILE}
 Install Log           : ${INSTALL_LOG}
===============================================================================

중요:
  sudo chmod 600 ${ENV_FILE}
  sudo cat ${SECRETS_FILE}

서비스 확인:
  systemctl status elasticsearch --no-pager
  systemctl status kibana --no-pager
  systemctl status logstash --no-pager
  systemctl status nginx --no-pager
  systemctl status vsftpd --no-pager
  sudo elk-ops status
  sudo elk-ops indices
  sudo elk-ops ingest
  sudo elk-check /etc/elk-auto/elk.env
  sudo elk-report
  # 점검 웹페이지: http://<서버IP>:${ELK_REPORT_WEB_PORT}/
RESULT

if istrue "$LS_TCP_ENABLED"; then echo " Logstash TCP Input     : ${server_ip}:${LS_TCP_PORT}"; fi
if istrue "$LS_UDP_ENABLED"; then echo " Logstash UDP Input     : ${server_ip}:${LS_UDP_PORT}"; fi
if istrue "$LS_BEATS_ENABLED"; then echo " Logstash Beats Input   : ${server_ip}:${LS_BEATS_PORT}"; fi
if istrue "$LS_HTTP_ENABLED"; then echo " Logstash HTTP Input    : ${server_ip}:${LS_HTTP_PORT}"; fi

echo
# Refresh the full HTML report only after the component snapshot has been written.
if istrue "$ELK_REPORT_WEB_ENABLED" && [[ -x /usr/local/sbin/elk-report ]]; then
  _security_report_rc=0
  timeout 180 /usr/local/sbin/elk-report --no-color >/dev/null 2>&1 || _security_report_rc=$?
  if (( _security_report_rc > 2 )); then warn "점검 리포트 자동 갱신 실패 — 웹에서 새로고침하거나 sudo elk-report를 실행하세요."; fi
fi
ok_msg "ELK 설치가 모두 완료되었습니다. (로그: $INSTALL_LOG)"
printf '%s\n' 'ELK_INSTALL_VERIFIED=1'
ELK_DONE=1

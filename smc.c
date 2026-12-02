// heat-sensors: unprivileged AppleSMC temperature reader.
// Enumerates every SMC key, decodes flt/sp78 values, and reports:
//   cpu    - mean of core sensors (Tp*/Te* on Apple silicon, TC** on Intel)
//   max    - hottest core sensor
//   cluster- mean of TC* cluster sensors (fallback when no core keys exist)
//   hotspot- hottest of all valid temperature sensors
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <IOKit/IOKitLib.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9

typedef struct {
  uint32_t key;
  struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
  struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimit;
  struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
  uint8_t result, status, data8;
  uint32_t data32;
  uint8_t bytes[32];
} SMCKeyData_t;

static io_connect_t g_conn;

static int smc_call(SMCKeyData_t *in, SMCKeyData_t *out) {
  size_t out_size = sizeof(SMCKeyData_t);
  return IOConnectCallStructMethod(g_conn, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData_t), out, &out_size);
}

static int read_key(uint32_t key, SMCKeyData_t *val) {
  SMCKeyData_t in, out;
  memset(&in, 0, sizeof(in));
  memset(&out, 0, sizeof(out));
  in.key = key;
  in.data8 = SMC_CMD_READ_KEYINFO;
  if (smc_call(&in, &out) != 0) return 0;
  val->keyInfo = out.keyInfo;
  in.keyInfo.dataSize = out.keyInfo.dataSize;
  in.data8 = SMC_CMD_READ_BYTES;
  if (smc_call(&in, &out) != 0) return 0;
  memcpy(val->bytes, out.bytes, sizeof(val->bytes));
  return 1;
}

static int decode(const SMCKeyData_t *v, double *celsius) {
  char type[5] = {0};
  uint32_t t = v->keyInfo.dataType;
  type[0] = (char)((t >> 24) & 0xff);
  type[1] = (char)((t >> 16) & 0xff);
  type[2] = (char)((t >> 8) & 0xff);
  type[3] = (char)(t & 0xff);
  if (!strcmp(type, "flt ") && v->keyInfo.dataSize == 4) {
    float f;
    memcpy(&f, v->bytes, 4);
    *celsius = f;
  } else if (!strcmp(type, "sp78") && v->keyInfo.dataSize == 2) {
    int16_t raw;
    memcpy(&raw, v->bytes, 2);
    *celsius = raw / 256.0;
  } else {
    return 0;
  }
  return *celsius > 5.0 && *celsius < 125.0;
}

static void key_name(uint32_t k, char out[5]) {
  for (int i = 0; i < 4; i++) out[i] = (char)((k >> (24 - 8 * i)) & 0xff);
  out[4] = 0;
}

static int printable(const char *k) {
  for (int i = 0; i < 4; i++) if (k[i] < 32 || k[i] > 126) return 0;
  return 1;
}

int main(int argc, char **argv) {
  int show_keys = argc > 1 && !strcmp(argv[1], "--keys");
  io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (!svc) { fprintf(stderr, "heat-sensors: no AppleSMC service\n"); return 1; }
  if (IOServiceOpen(svc, mach_task_self(), 0, &g_conn) != KERN_SUCCESS) {
    fprintf(stderr, "heat-sensors: cannot open AppleSMC\n");
    return 1;
  }

  double core_sum = 0.0, core_max = 0.0, cluster_sum = 0.0, hotspot = 0.0;
  int core_n = 0, cluster_n = 0, valid_n = 0;
  printf("{\"sensors\":[");
  int first = 1;

  for (uint32_t i = 0; i < 8192; i++) {
    SMCKeyData_t in, out;
    memset(&in, 0, sizeof(in));
    memset(&out, 0, sizeof(out));
    in.data8 = SMC_CMD_READ_INDEX;
    in.data32 = i;
    if (smc_call(&in, &out) != 0 || out.key == 0) break;
    char name[5];
    key_name(out.key, name);
    if (!printable(name) || name[0] != 'T') continue;
    SMCKeyData_t v;
    memset(&v, 0, sizeof(v));
    if (!read_key(out.key, &v) || v.result != 0) continue;
    double c;
    if (!decode(&v, &c)) continue;
    valid_n++;
    if (c > hotspot) hotspot = c;
    if (name[1] == 'p' || name[1] == 'e') {
      core_sum += c;
      core_n++;
      if (c > core_max) core_max = c;
    } else if (name[1] == 'C') {
      cluster_sum += c;
      cluster_n++;
    }
    if (show_keys) {
      printf("%s{\"key\":\"%s\",\"c\":%.2f}", first ? "" : ",", name, c);
      first = 0;
    }
  }

  double cpu = core_n ? core_sum / core_n : (cluster_n ? cluster_sum / cluster_n : -1.0);
  double max = core_n ? core_max : (cluster_n ? cluster_sum / cluster_n : -1.0);
  printf("],");
  printf("\"cpu\":%.2f,\"max\":%.2f,\"cluster\":%.2f,\"hotspot\":%.2f,"
         "\"core_n\":%d,\"cluster_n\":%d,\"valid_n\":%d}\n",
         cpu, max, cluster_n ? cluster_sum / cluster_n : -1.0, hotspot,
         core_n, cluster_n, valid_n);
  return valid_n ? 0 : 1;
}

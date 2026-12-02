/*
 * Copyright (c) 2025,  Systems Group, ETH Zurich
 * All rights reserved.
 *
 * This file is part of the Coyote device driver for Linux.
 * Coyote can be found at: https://github.com/fpgasystems/Coyote
 *
 * This source code is free software; you can redistribute it and/or modify it
 * under the terms and conditions of the GNU General Public License,
 * version 2, as published by the Free Software Foundation.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
 * more details.
 *
 * The full GNU General Public License is included in this distribution in
 * the file called "COPYING". If not found, a copy of the GNU General Public  
 * License can be found <https://www.gnu.org/licenses/>.
 */

#include "coyote_sysfs.h"

ssize_t cyt_attr_ip_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    dbg_info("coyote-sysfs:  current IP address: 0x%08x, port: %d\n", bus_data->net_ip_addr, bus_data->qsfp);
    if (bus_data->n_net_ports > 1) {
        int sw = 0;
        for (int p = 0; p < bus_data->n_net_ports; p++) {
            sw += sprintf(buff + sw, "IP address: %08x, port: %d\n", cyt_net_ip(bus_data, p), p);
        }
        return sw;
    }
    return sprintf(buff, "IP address: %08x, port: %d\n", bus_data->net_ip_addr, bus_data->qsfp);
}

// "<ip>" sets the first port; "<port> <ip>" a given one, on shells with several ports
ssize_t cyt_attr_ip_store(struct kobject *kobj, struct kobj_attribute *attr, const char *buff, size_t count) {
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    int port = 0;
    uint32_t ip = 0;
    if (strchr(buff, ' ')) {
        if (sscanf(buff, "%d %08x", &port, &ip) != 2) {
            return -EINVAL;
        }
    } else if (sscanf(buff, "%08x", &ip) != 1) {
        return -EINVAL;
    }
    if (port < 0 || port >= bus_data->n_net_ports) {
        return -EINVAL;
    }

    dbg_info("coyote-sysfs:  setting IP address to: %08x, port %d\n", ip, port);
    cyt_set_net_ip(bus_data, port, ip);

    return count;
}

ssize_t cyt_attr_mac_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    dbg_info("coyote-sysfs:  current MAC address: 0x%012llx, port: %d\n", bus_data->net_mac_addr, bus_data->qsfp);
    if (bus_data->n_net_ports > 1) {
        int sw = 0;
        for (int p = 0; p < bus_data->n_net_ports; p++) {
            sw += sprintf(buff + sw, "MAC address: %012llx, port: %d\n", cyt_net_mac(bus_data, p), p);
        }
        return sw;
    }
    return sprintf(buff, "MAC address: %012llx, port: %d\n", bus_data->net_mac_addr, bus_data->qsfp);
}

// "<mac>" sets the first port; "<port> <mac>" a given one, on shells with several ports
ssize_t cyt_attr_mac_store(struct kobject *kobj, struct kobj_attribute *attr, const char *buff, size_t count) {
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    int port = 0;
    uint64_t mac = 0;
    if (strchr(buff, ' ')) {
        if (sscanf(buff, "%d %012llx", &port, &mac) != 2) {
            return -EINVAL;
        }
    } else if (sscanf(buff, "%012llx", &mac) != 1) {
        return -EINVAL;
    }
    if (port < 0 || port >= bus_data->n_net_ports) {
        return -EINVAL;
    }

    dbg_info("coyote-sysfs:  setting MAC address to: %012llx, port: %d\n", mac, port);
    cyt_set_net_mac(bus_data, port, mac);

    return count;
}

ssize_t cyt_attr_eost_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    dbg_info("coyote-sysfs:  current EOS time [clock cycles]: %lld\n", bus_data->eost);
    return sprintf(buff, "EOST: %lld\n", bus_data->eost);
}

ssize_t cyt_attr_eost_store(struct kobject *kobj, struct kobj_attribute *attr, const char *buff, size_t count) {
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    sscanf(buff,"%lld",&bus_data->eost);
    dbg_info("coyote-sysfs:  setting EOST to: %lld clock cycles\n", bus_data->eost);
    bus_data->stat_cnfg->reconfig_eost = eost;

    return count;
}

static int nstats_port(char *buff, int port, uint64_t *net_debug) {
    return sprintf(buff, "\n -- \033[31m\e[1mNET STATS\033[0m\e[0m QSFP%d\n\n"
        "RX pkgs: %lld\n"
        "TX pkgs: %lld\n"
        "ARP RX pkgs: %lld\n"
        "ARP TX pkgs: %lld\n"
        "ICMP RX pkgs: %lld\n"
        "ICMP TX pkgs: %lld\n"
        "TCP RX pkgs: %lld\n"
        "TCP TX pkgs: %lld\n"
        "ROCE RX pkgs: %lld\n"
        "ROCE TX pkgs: %lld\n"
        "IBV RX pkgs: %lld\n"
        "IBV TX pkgs: %lld\n"
        "PSN drop cnt: %lld\n"
        "Retrans cnt: %lld\n"
        "TCP session cnt: %lld\n"
        "STRM down: %lld\n\n", 
        port,
        LOW_32 (net_debug[0]),
        HIGH_32(net_debug[0]),
        LOW_32 (net_debug[1]),
        HIGH_32(net_debug[1]),
        LOW_32 (net_debug[2]),
        HIGH_32(net_debug[2]),
        LOW_32 (net_debug[3]),
        HIGH_32(net_debug[3]),
        LOW_32 (net_debug[4]),
        HIGH_32(net_debug[4]),
        LOW_32 (net_debug[5]),
        HIGH_32(net_debug[5]),
        LOW_32 (net_debug[6]),
        HIGH_32(net_debug[6]),
        LOW_32 (net_debug[7]),
        LOW_32 (net_debug[8])
    );
}

// shell_slave DCMAC_STATUS_REG (DCMAC1_STATUS_REG for the second), see network_dcmac_ports'
// m_status: dcmac_reset_ctrl's status (state 14 is the end of the sequence), each GT quad's
// reset-done and power good, its LCPLL locks (bit 36 set if the image has them) and GT reset retries
static int dcmac_status(char *buff, int dcmac, uint64_t v) {
    int sw = sprintf(buff, " -- \033[31m\e[1mDCMAC %d\033[0m\e[0m (ports %d, %d)\n\n"
        "Status: 0x%08llx\n"
        "Reset state: %lld (14: done), sequences: %lld, GT reset: %lld\n"
        "GT reset done TX/RX: now %lld/%lld, seen %lld/%lld, lost since %lld/%lld, wait timed out: %lld\n"
        "Core reset TX/RX: %lld/%lld, datapath reset released: %lld\n"
        "Quad 0 TX/RX done, power good: %lld/%lld %lld\n"
        "Quad 1 TX/RX done, power good: %lld/%lld %lld\n",
        dcmac, 2 * dcmac, 2 * dcmac + 1,
        v, v & 0x1f, (v >> 16) & 0xff, (v >> 5) & 1,
        (v >> 8) & 1, (v >> 9) & 1, (v >> 6) & 1, (v >> 7) & 1, (v >> 13) & 1, (v >> 14) & 1, (v >> 15) & 1,
        (v >> 11) & 1, (v >> 12) & 1, (v >> 10) & 1,
        (v >> 24) & 1, (v >> 25) & 1, (v >> 26) & 1,
        (v >> 27) & 1, (v >> 28) & 1, (v >> 29) & 1);
    if ((v >> 36) & 1) {
        sw += sprintf(buff + sw, "LCPLL lock HSCLK0/HSCLK1: quad 0 %lld/%lld, quad 1 %lld/%lld\n",
            (v >> 32) & 1, (v >> 33) & 1, (v >> 34) & 1, (v >> 35) & 1);
    } else {
        sw += sprintf(buff + sw, "LCPLL lock: not in this image\n");
    }
    sw += sprintf(buff + sw, "GT reset retries: latest sequence quad 0 %lld, quad 1 %lld; "
        "since configuration quad 0 %lld, quad 1 %lld\n\n",
        (v >> 40) & 0xf, (v >> 44) & 0xf, (v >> 48) & 0xff, (v >> 56) & 0xff);
    return sw;
}

// One block per network port (QSFP0, QSFP1, ...), then with several ports each DCMAC's
ssize_t cyt_attr_nstats_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data);

    uint64_t net_debug[N_NET_STAT_REGS];
    int sw = 0;

    for (int p = 0; p < bus_data->n_net_ports; p++) {
        volatile uint64_t *regs = cyt_net_debug(bus_data, p);
        for (int i = 0; i < N_NET_STAT_REGS; i++) {
            net_debug[i] = regs[i];
        }
        sw += nstats_port(buff + sw, bus_data->n_net_ports > 1 ? p : bus_data->qsfp, net_debug);
    }

    if (bus_data->n_net_ports > 1) {
        sw += dcmac_status(buff + sw, 0, bus_data->shell_cnfg->dcmac_status);
    }
    if (bus_data->n_net_ports > 2) {
        sw += dcmac_status(buff + sw, 1, bus_data->shell_cnfg->dcmac1_status);
    }
    return sw;
}

ssize_t cyt_attr_hstats_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data);

    int sw = 0;
    sw += sprintf(buff, "\n -- \033[31m\e[1mHOST DMA STATS\033[0m\e[0m\n\n");
    if(bus_data->n_fpga_chan >= 1) {
        sw += sprintf(buff + strlen(buff), 
            "CHANNEL 0:\n"
            "request cnt H2C: %lld\n"
            "request cnt C2H: %lld\n"
            "completion cnt H2C: %lld\n"
            "completion cnt C2H: %lld\n"
            "beat cnt H2C: %lld\n"
            "beat cnt C2H: %lld\n",
            
            LOW_32 (bus_data->shell_cnfg->hdma_debug[0]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[0]),
            LOW_32 (bus_data->shell_cnfg->hdma_debug[1]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[1]),
            LOW_32 (bus_data->shell_cnfg->hdma_debug[2]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[2])
        );
    }
    if(bus_data->n_fpga_chan >= 2) {
        sw += sprintf(buff + strlen(buff), 
            "CHANNEL 1:\n"
            "request cnt H2C: %lld\n"
            "request cnt C2H: %lld\n"
            "completion cnt H2C: %lld\n"
            "completion cnt C2H: %lld\n"
            "beat cnt H2C: %lld\n"
            "beat cnt C2H: %lld\n",
            
            LOW_32 (bus_data->shell_cnfg->hdma_debug[3]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[3]),
            LOW_32 (bus_data->shell_cnfg->hdma_debug[4]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[4]),
            LOW_32 (bus_data->shell_cnfg->hdma_debug[5]),
            HIGH_32(bus_data->shell_cnfg->hdma_debug[5])
        );
    }

    return sw;
}

ssize_t cyt_attr_prstats_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    int sw = 0;
    sw += sprintf(buff, "\n -- \033[31m\e[1mDMA PR STATS\033[0m\e[0m\n\n");
    sw += sprintf(buff + strlen(buff), 
        "CHANNEL 2:\n"
        "request cnt H2C: %d\n"
        "request cnt C2H: %d\n"
        "completion cnt H2C: %d\n"
        "completion cnt C2H: %d\n"
        "beat cnt H2C: %d\n"
        "beat cnt C2H: %d\n",

        (bus_data->stat_cnfg->hdma_debug[0]),
        (bus_data->stat_cnfg->hdma_debug[1]),
        (bus_data->stat_cnfg->hdma_debug[2]),
        (bus_data->stat_cnfg->hdma_debug[3]),
        (bus_data->stat_cnfg->hdma_debug[4]),
        (bus_data->stat_cnfg->hdma_debug[5])
    );

    #ifdef PLATFORM_VERSAL
    sw += sprintf(
        buff + strlen(buff), 
        "On Versal devices, PR data goes fully through the NoC.\n"
        "As such, it's not possible to monitor the number of data beats in the pr_stats module.\n"
        "Hence, beatch count H2C is always 0.\n\n"
    );
    #endif

    return sw;
}

#ifdef PLATFORM_ULTRASCALE_PLUS
ssize_t cyt_attr_engines_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    int sw = 0;
    uint32_t val;
    sw += sprintf(buff, "\n -- \033[31m\e[1mENGINE STATUS\033[0m\e[0m\n\n");
    if(bus_data->n_fpga_chan >= 1) {
        val = ioread32(&bus_data->engine_h2c[0]->regs->status);
        sw += sprintf(buff, "chan 0 h2c: 0x%08x\n", val);
    }

    if(bus_data->n_fpga_chan >= 1) {
        val = ioread32(&bus_data->engine_c2h[0]->regs->status);
        sw += sprintf(buff + strlen(buff), "chan 0 c2h: 0x%08x\n", val);
    }

    if(bus_data->n_fpga_chan >= 2) {
        val = ioread32(&bus_data->engine_h2c[1]->regs->status);
        sw += sprintf(buff + strlen(buff), "chan 1 h2c: 0x%08x\n", val);
    }

    if(bus_data->n_fpga_chan >= 2) {
        val = ioread32(&bus_data->engine_c2h[1]->regs->status);
        sw += sprintf(buff + strlen(buff), "chan 1 c2h: 0x%08x\n", val);
    }

    if(bus_data->n_fpga_chan >= 3) {
        val = ioread32(&bus_data->engine_h2c[2]->regs->status);
        sw += sprintf(buff + strlen(buff), "chan 2 h2c: 0x%08x\n", val);
    }

    if(bus_data->n_fpga_chan >= 3) {
        val = ioread32(&bus_data->engine_c2h[2]->regs->status);
        sw += sprintf(buff + strlen(buff), "chan 2 c2h: 0x%08x\n", val);
    }

    return sw;
}
#endif

ssize_t cyt_attr_cnfg_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    return sprintf(buff, "\n -- \033[31m\e[1mCONFIG\033[0m\e[0m\n\n"
        "probe shell ID: %08x\n"
        "number of channels: %d\n"
        "number of vFPGAs: %d\n"
        "enabled streams: %d\n"
        "enabled memory: %d\n"
        "enabled dynamic reconfiguration: %d\n"
        "enabled RDMA: %d\n"
        "enabled TCP/IP: %d\n"
        "enabled AVX: %d\n"
        "enabled writeback: %d\n"
        "tlb regular order: %lld\n"
        "tlb regular assoc: %d\n"
        "tlb regular page size: %lld\n"
        "tlb hugepage order: %lld\n"
        "tlb hugepage assoc: %d\n"
        "tlb hugepage page size: %lld\n\n",
        
        bus_data->probe_shell,
        bus_data->n_fpga_chan,
        bus_data->n_fpga_reg,
        bus_data->en_strm,
        bus_data->en_mem,
        bus_data->en_pr,
        bus_data->en_rdma,
        bus_data->en_tcp,
        bus_data->en_avx,
        bus_data->en_wb,
        bus_data->stlb_meta->key_size,
        bus_data->stlb_meta->assoc,
        bus_data->stlb_meta->page_size,
        bus_data->ltlb_meta->key_size,
        bus_data->ltlb_meta->assoc,
        bus_data->ltlb_meta->page_size
    );
}

#ifdef PLATFORM_VERSAL
ssize_t cyt_attr_qdma_debug_regs_show(struct kobject *kobj, struct kobj_attribute *attr, char *buff) {   
    struct bus_driver_data *bus_data = container_of(kobj, struct bus_driver_data, cyt_kobj);
    BUG_ON(!bus_data); 

    return sprintf(buff, "\n -- \033[31m\e[1mQDMA DEBUG REGISTERS\033[0m\e[0m\n\n"
        "QDMA_C2H_ERR_STAT (0xAF0): 0x%x\n"
        "QDMA_C2H_FATAL_ERR_STAT (0xAF8): 0x%x\n"
        "QDMA_RAM_SBE_STS_A (0xF4): 0x%x\n"
        "QDMA_RAM_DBE_STS_A (0xFC): 0x%x\n"
        "QDMA_C2H_MM_Error_Code (0x1058): 0x%x\n"
        "QDMA_H2C_MM_Error_Code (0x1258): 0x%x\n"
        "QDMA_GLBL_TRQ_ERR_STS (0x264): 0x%x\n"
        "QDMA_GLBL_DSC_ERR_STS (0x254): 0x%x\n"
        "QDMA_GLBL_ERR_STAT (0x248): 0x%x\n"
        "QDMA_FAB_THR_LOG (0x314): 0x%x\n\n",

        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0xAF0),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0xAF8),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0xF4),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0xFC),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x1058),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x1258),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x264),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x254),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x248),
        ioread32(bus_data->bar[BAR_DMA_CONFIG] + 0x314)
    );
}
#endif

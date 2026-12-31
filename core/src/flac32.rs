//! Minimal pure-Rust sequential FLAC decoder supporting up to 32-bit samples.
//! Used as a fallback because `symphonia 0.5.5` does not decode 32-bit FLAC frames.

use std::fs;
use std::path::Path;

pub struct Flac32Decoder {
    data: Vec<u8>,
    bit_pos: usize,
    overrun: bool,
    pub sample_rate: f64,
    pub channels: usize,
    pub bps: u32,
    pub total_samples: usize,
    pub or_all: i64,
    ch_buf: Vec<Vec<i64>>,
    pending_mono: Vec<f32>,
    finished: bool,
}

impl Flac32Decoder {
    pub fn open(path: &Path) -> Option<Self> {
        let data = fs::read(path).ok()?;
        let len = data.len();
        if len < 42 {
            return None;
        }
        let mut p = 0usize;
        // Skip optional ID3v2 header
        if data[0] == b'I' && data[1] == b'D' && data[2] == b'3' && len > 10 {
            p = 10
                + (((data[6] & 0x7F) as usize) << 21
                    | ((data[7] & 0x7F) as usize) << 14
                    | ((data[8] & 0x7F) as usize) << 7
                    | (data[9] & 0x7F) as usize);
        }
        if p + 4 >= len || &data[p..p + 4] != b"fLaC" {
            return None;
        }
        p += 4;
        let mut sr = 0usize;
        let mut ch = 0usize;
        let mut bp = 0u32;
        let mut total = 0usize;
        let mut got = false;
        while p + 4 <= len {
            let hdr = data[p];
            let last = (hdr & 0x80) != 0;
            let btype = hdr & 0x7F;
            let l = ((data[p + 1] as usize) << 16) | ((data[p + 2] as usize) << 8) | data[p + 3] as usize;
            p += 4;
            if btype == 0 && l >= 34 && p + 34 <= len {
                let mut v = 0u64;
                for i in 0..8 {
                    v = (v << 8) | data[p + 10 + i] as u64;
                }
                sr = (v >> 44) as usize;
                ch = ((v >> 41) & 7) as usize + 1;
                bp = ((v >> 36) & 31) as u32 + 1;
                total = (v & 0xFFFFFFFFF) as usize;
                got = true;
            }
            p += l;
            if last {
                break;
            }
        }
        if !got || sr == 0 || ch == 0 || p >= len {
            return None;
        }
        Some(Self {
            data,
            bit_pos: p * 8,
            overrun: false,
            sample_rate: sr as f64,
            channels: ch,
            bps: bp,
            total_samples: total,
            or_all: 0,
            ch_buf: (0..ch).map(|_| vec![0i64; 65536 + 64]).collect(),
            pending_mono: Vec::new(),
            finished: false,
        })
    }

    #[inline(always)]
    fn peek64(&self) -> u64 {
        let byte = self.bit_pos >> 3;
        let len = self.data.len();
        let w = if byte + 8 <= len {
            u64::from_be_bytes(self.data[byte..byte + 8].try_into().unwrap())
        } else {
            let mut tmp = [0u8; 8];
            let avail = len.saturating_sub(byte).min(8);
            if avail > 0 {
                tmp[..avail].copy_from_slice(&self.data[byte..byte + avail]);
            }
            u64::from_be_bytes(tmp)
        };
        w << (self.bit_pos & 7)
    }

    #[inline(always)]
    fn bits(&mut self, n: usize) -> u64 {
        if n == 0 {
            return 0;
        }
        let v = self.peek64() >> (64 - n);
        self.bit_pos += n;
        if self.bit_pos > self.data.len() * 8 {
            self.overrun = true;
        }
        v
    }

    #[inline(always)]
    fn signed(&mut self, n: usize) -> i64 {
        if n == 0 {
            return 0;
        }
        let v = self.bits(n) as i64;
        (v << (64 - n)) >> (64 - n)
    }

    #[inline(always)]
    fn unary(&mut self) -> usize {
        let mut count = 0usize;
        let max_bits = self.data.len() * 8;
        loop {
            let w = self.peek64();
            let avail = 64 - (self.bit_pos & 7);
            let lz = w.leading_zeros() as usize;
            if lz < avail {
                self.bit_pos += lz + 1;
                return count + lz;
            }
            count += avail;
            self.bit_pos += avail;
            if self.bit_pos > max_bits {
                self.overrun = true;
                return count;
            }
        }
    }

    fn residual(&mut self, ch: usize, order: usize, n: usize) -> bool {
        let method = self.bits(2);
        if method > 1 {
            return false;
        }
        let (pbits, esc) = if method == 0 { (4, 15) } else { (5, 31) };
        let porder = self.bits(4) as usize;
        let parts = 1usize << porder;
        let ps = n >> porder;
        if ps < order || (n & (parts - 1)) != 0 {
            return false;
        }
        let mut i = order;
        for p in 0..parts {
            let cnt = if p == 0 { ps - order } else { ps };
            let param = self.bits(pbits);
            if param == esc {
                let nb = self.bits(5) as usize;
                for _ in 0..cnt {
                    self.ch_buf[ch][i] = self.signed(nb);
                    i += 1;
                }
            } else {
                let pr = param as usize;
                for _ in 0..cnt {
                    let q = self.unary() as u64;
                    let r = if pr > 0 { self.bits(pr) } else { 0 };
                    let v = (q << pr) | r;
                    let sv = ((v >> 1) as i64) ^ -((v & 1) as i64);
                    self.ch_buf[ch][i] = sv;
                    i += 1;
                }
            }
            if self.overrun {
                return false;
            }
        }
        true
    }

    fn subframe(&mut self, ch: usize, n: usize, bps: usize) -> bool {
        if self.bits(1) != 0 {
            return false;
        }
        let stype = self.bits(6);
        let mut wasted = 0usize;
        if self.bits(1) == 1 {
            wasted = self.unary() + 1;
        }
        if bps <= wasted || bps - wasted > 33 {
            return false;
        }
        let sb = bps - wasted;
        if stype == 0 {
            let c = self.signed(sb);
            for i in 0..n {
                self.ch_buf[ch][i] = c;
            }
        } else if stype == 1 {
            for i in 0..n {
                self.ch_buf[ch][i] = self.signed(sb);
            }
        } else if (8..=12).contains(&stype) {
            let order = (stype - 8) as usize;
            if order > n {
                return false;
            }
            for i in 0..order {
                self.ch_buf[ch][i] = self.signed(sb);
            }
            if !self.residual(ch, order, n) {
                return false;
            }
            let buf = &mut self.ch_buf[ch];
            match order {
                1 => {
                    for i in 1..n {
                        buf[i] = buf[i].wrapping_add(buf[i - 1]);
                    }
                }
                2 => {
                    for i in 2..n {
                        buf[i] = buf[i].wrapping_add(2 * buf[i - 1] - buf[i - 2]);
                    }
                }
                3 => {
                    for i in 3..n {
                        buf[i] = buf[i].wrapping_add(3 * buf[i - 1] - 3 * buf[i - 2] + buf[i - 3]);
                    }
                }
                4 => {
                    for i in 4..n {
                        buf[i] = buf[i].wrapping_add(
                            4 * buf[i - 1] - 6 * buf[i - 2] + 4 * buf[i - 3] - buf[i - 4],
                        );
                    }
                }
                _ => {}
            }
        } else if stype >= 32 {
            let order = ((stype & 31) + 1) as usize;
            if order > n {
                return false;
            }
            for i in 0..order {
                self.ch_buf[ch][i] = self.signed(sb);
            }
            let prec = self.bits(4) as usize + 1;
            if prec == 16 {
                return false;
            }
            let shift = self.signed(5).max(0) as u32;
            let mut coef = vec![0i64; order];
            for c in &mut coef {
                *c = self.signed(prec);
            }
            if !self.residual(ch, order, n) {
                return false;
            }
            let buf = &mut self.ch_buf[ch];
            for i in order..n {
                let mut s: i64 = 0;
                for j in 0..order {
                    s = s.wrapping_add(coef[j].wrapping_mul(buf[i - 1 - j]));
                }
                buf[i] = buf[i].wrapping_add(s >> shift);
            }
        } else {
            return false;
        }
        if wasted > 0 {
            let buf = &mut self.ch_buf[ch];
            for i in 0..n {
                buf[i] <<= wasted;
            }
        }
        !self.overrun
    }

    fn decode_frame(&mut self) -> bool {
        self.bit_pos = (self.bit_pos + 7) & !7;
        if self.bit_pos / 8 + 6 > self.data.len() {
            return false;
        }
        if self.bits(14) != 0x3FFE {
            return false;
        }
        let _ = self.bits(2);
        let bs_code = self.bits(4);
        let sr_code = self.bits(4);
        let ch_assign = self.bits(4);
        let ss_code = self.bits(3);
        let _ = self.bits(1);
        let b0 = self.bits(8) as u8;
        if b0 >= 0xC0 {
            let mut extra = 0usize;
            let mut m = 0x40u8;
            while (b0 & m) != 0 {
                extra += 1;
                m >>= 1;
            }
            let _ = self.bits(8 * extra);
        }
        let n = match bs_code {
            1 => 192,
            2..=5 => 576 << (bs_code - 2),
            6 => self.bits(8) as usize + 1,
            7 => self.bits(16) as usize + 1,
            8..=15 => 256 << (bs_code - 8),
            _ => return false,
        };
        if sr_code == 12 {
            let _ = self.bits(8);
        } else if sr_code == 13 || sr_code == 14 {
            let _ = self.bits(16);
        }
        let _ = self.bits(8); // CRC-8
        let fb = match ss_code {
            1 => 8,
            2 => 12,
            4 => 16,
            5 => 20,
            6 => 24,
            7 => 32,
            _ => self.bps,
        } as usize;
        let nch = if ch_assign < 8 {
            ch_assign as usize + 1
        } else {
            2
        };
        if nch != self.channels || n > 65536 {
            return false;
        }
        for c in 0..nch {
            let mut sb = fb;
            if (ch_assign == 8 && c == 1)
                || (ch_assign == 9 && c == 0)
                || (ch_assign == 10 && c == 1)
            {
                sb += 1;
            }
            if !self.subframe(c, n, sb) {
                return false;
            }
        }
        self.bit_pos = (self.bit_pos + 7) & !7;
        self.bit_pos += 16; // CRC-16

        if ch_assign == 8 {
            for i in 0..n {
                self.ch_buf[1][i] = self.ch_buf[0][i] - self.ch_buf[1][i];
            }
        } else if ch_assign == 9 {
            for i in 0..n {
                self.ch_buf[0][i] += self.ch_buf[1][i];
            }
        } else if ch_assign == 10 {
            for i in 0..n {
                let side = self.ch_buf[1][i];
                let mid = (self.ch_buf[0][i] << 1) | (side & 1);
                self.ch_buf[0][i] = (mid + side) >> 1;
                self.ch_buf[1][i] = (mid - side) >> 1;
            }
        }

        let scale = 1.0f32 / (2.0f64.powi((fb as i32) - 1) as f32);
        let mut orv = 0i64;
        for c in 0..nch {
            for i in 0..n {
                orv |= self.ch_buf[c][i];
            }
        }
        self.or_all |= orv;

        self.pending_mono.reserve(n);
        for i in 0..n {
            let mut acc = 0.0f32;
            for c in 0..nch {
                acc += self.ch_buf[c][i] as f32 * scale;
            }
            self.pending_mono.push(acc / nch as f32);
        }
        true
    }

    pub fn read_mono_chunk(&mut self, max_frames: usize) -> Option<(Vec<f32>, f32)> {
        while self.pending_mono.len() < max_frames && !self.finished {
            if !self.decode_frame() {
                self.finished = true;
            }
        }
        if self.pending_mono.is_empty() {
            return None;
        }
        let k = max_frames.min(self.pending_mono.len());
        let out: Vec<f32> = self.pending_mono.drain(0..k).collect();
        let mut pk = 0.0f32;
        for &s in &out {
            let a = s.abs();
            if a > pk {
                pk = a;
            }
        }
        Some((out, pk))
    }

    pub fn effective_bits(&self) -> Option<u32> {
        if self.or_all == 0 {
            None
        } else {
            let tz = self.or_all.trailing_zeros();
            Some(self.bps.saturating_sub(tz).max(1))
        }
    }
}

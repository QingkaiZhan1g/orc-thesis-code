% Multi-fluid Subcritical ORC — parfor 并行版
% 计算模块与单流体版完全一致，仅增加 fluid_list + parfor 包装
clc; clear; close all;

%% =========================================================
fluid_list = {
    'REFPROP::Propane';       'REFPROP::Pentane';       'REFPROP::Isopentane';
    'REFPROP::Cyclopentane';  'REFPROP::Butane';        'REFPROP::Isobutane';
    'REFPROP::Hexane';        'REFPROP::Cyclohexane';   'REFPROP::Propylene';
    'REFPROP::Benzene';       'REFPROP::Toluene';       'REFPROP::Acetone';
    'REFPROP::R11';           'REFPROP::R113';          'REFPROP::R123';
    'REFPROP::R134a';         'REFPROP::R245fa';        'REFPROP::R245ca';
    'REFPROP::R365MFC';       'REFPROP::R236EA';        'REFPROP::R152a';
    'REFPROP::R227ea';        'REFPROP::R1234yf';       'REFPROP::R1234ze(E)';
    'REFPROP::MDM';           'REFPROP::MD2M';          'REFPROP::MD3M';
    'REFPROP::MD4M';          'REFPROP::MM';            'REFPROP::D4';
    'REFPROP::D5';            'REFPROP::D6';
    'REFPROP::1-Butene';      'REFPROP::cis-2-Butene';  'REFPROP::trans-2-Butene';
    'REFPROP::Isobutene';     'REFPROP::Neopentane';     'REFPROP::Isohexane';
    'REFPROP::Heptane';       'REFPROP::Octane';         'REFPROP::Nonane';
    'REFPROP::Decane';        'REFPROP::R218';           'REFPROP::R236fa';
    'REFPROP::RC318';         'REFPROP::C4F10';
};
nFluid = numel(fluid_list);

%% ---------- 边界条件（公共）----------
Tsh_C      = 10;         % 过热度
dTe_pp_C   = 5;          % 蒸发器夹点温度
dTcond_C   = 5;          % 冷凝器夹点温度
dTsc       = 4;          % 过冷度
T_sweep_C  = 30:1:60;    % 冷凝水温度扫描范围
P_threshold = 1e3;       % 最低冷凝压力 1 kPa
eta_p      = 0.80;
eta_p_co   = 0.80;
eta_m      = 0.98;
eta_g      = 0.98;
eta_t      = 0.75;
H_co       = 20;
T0         = 20 + 273.15;
P0         = 0.1e6;
Tc_in_C    = T0 - 273.15;
m_he       = 150;
The_in_C   = 180;
The_in_K   = The_in_C + 273.15;

%% ---------- 开关设定 ----------
dp_key   = true;
dTSC_key = true;
simply_parasitic = false;
IHE_configs = [true, false];          % ← 两个配置
nCfg = numel(IHE_configs);

%% ---------- 压降设定 ----------
if dp_key
    dp_evap_wf  = 0.02;
    dp_evap_hs  = 0.00;
    dp_cond_cs  = 0.00;
    if Tsh_C == 0
        dp_sh       = 0;
        dp_cond_des = 0;
    else
        dp_sh       = 0.01;
        dp_cond_des = 0.01;
    end
    dp_rec_CS = 50e3;
    dp_rec_HS = 0.02;
else
    dp_evap_wf  = 0;
    dp_evap_hs  = 0;
    dp_cond_des = 0;
    dp_cond_cs  = 0;
    dp_sh       = 0;
    dp_rec_CS   = 0;
    dp_rec_HS   = 0;
end

%% ---------- IHE 最小温差 ----------
dT_HX_IHE = 6;

%%\
n_evap = 200;

%% ---------- 启动并行池 ----------
if isempty(gcp('nocreate'))
    parpool('local', 6);
end

%% ---------- 结果结构体预分配 ----------
R = struct();
for cfg = 1:nCfg
    R(cfg).IHE     = IHE_configs(cfg);
    R(cfg).fluid   = cell(nFluid,1);
    R(cfg).Tc      = nan(nFluid,1);
    R(cfg).Pc      = nan(nFluid,1);
    R(cfg).MW      = nan(nFluid,1);
    R(cfg).ratio   = nan(nFluid,1);
    R(cfg).P4      = nan(nFluid,1);
    R(cfg).Wnet    = nan(nFluid,1);
    R(cfg).eta_th  = nan(nFluid,1);
    R(cfg).eta_ex  = nan(nFluid,1);
    R(cfg).C_spec  = nan(nFluid,1);
    R(cfg).C_total = nan(nFluid,1);
    R(cfg).VFR     = nan(nFluid,1);
    R(cfg).Pe      = nan(nFluid,1);
    R(cfg).P5      = nan(nFluid,1);
    R(cfg).P1      = nan(nFluid,1);
    R(cfg).m_f     = nan(nFluid,1);
    R(cfg).Tsel    = nan(nFluid,1);
    R(cfg).Psel    = nan(nFluid,1);
    R(cfg).cflag   = cell(nFluid,1);
    R(cfg).status  = cell(nFluid,1);
end

for cfg = 1:nCfg %[output:group:9794bf56]
    IHE_key = IHE_configs(cfg);
    fprintf('\n===== Running config %d/%d: IHE = %d =====\n', cfg, nCfg, IHE_key); %[output:4bd918db] %[output:44ed67ac]

    %% ---- parfor 临时变量 ----
    t_fluid  = cell(nFluid,1);   t_status = cell(nFluid,1);
    t_cflag  = cell(nFluid,1);
    t_Tc     = nan(nFluid,1);    t_Pc      = nan(nFluid,1);
    t_MW     = nan(nFluid,1);    t_ratio   = nan(nFluid,1);
    t_P4     = nan(nFluid,1);    t_T1 = nan(nFluid,1);
    t_Wnet    = nan(nFluid,1);   t_eta_th = nan(nFluid,1);   
    t_eta_ex  = nan(nFluid,1);   t_C_spec = nan(nFluid,1);   
    t_C_total = nan(nFluid,1);   t_VFR    = nan(nFluid,1);    
    t_Pe      = nan(nFluid,1);   t_P5     = nan(nFluid,1);    
    t_Tsel    = nan(nFluid,1);   t_Psel   = nan(nFluid,1);


%% =========================================================
%%  parfor 主循环
%% =========================================================
parfor iFluid = 1:nFluid %[output:87a0bc10] %[output:8d030b02] %[output:581907f4]
    fluid = fluid_list{iFluid};
    try  
    %% ---------- 参考状态 ----------
    py.CoolProp.CoolProp.set_reference_state(fluid, 'DEF');

    %% ---------- 临界参数 ----------
    Pc = double(py.CoolProp.CoolProp.PropsSI('Pcrit', fluid));
    Tc = double(py.CoolProp.CoolProp.PropsSI('Tcrit',  fluid));

    %% ---------- 死态性质 ----------
    h0_hf = double(py.CoolProp.CoolProp.PropsSI('H','T',T0,'P',P0,'Water'));
    s0_hf = double(py.CoolProp.CoolProp.PropsSI('S','T',T0,'P',P0,'Water'));
    h0_wf = double(py.CoolProp.CoolProp.PropsSI('H','T',T0,'P',P0,fluid));
    s0_wf = double(py.CoolProp.CoolProp.PropsSI('S','T',T0,'P',P0,fluid));

    %% =========================================================
    %%  主计算（单一 IHE 配置）— 与单流体版完全一致
    %% =========================================================

    %% =========================================================
    %%  冷凝温度扫描：从 30°C 往上，P_sat ≥ 1 kPa 即锁定
    %% =========================================================
    %%  Logic:
    %%    1. Sweep T_cond from 30°C to 60°C in 1°C steps
    %%    2. At each step, compute P_sat = P(T, Q=0)
    %%    3. Lock at the LOWEST T where P_sat ≥ P_threshold (1 kPa)
    %%       → best efficiency (lowest condensing temperature)
    %%    4. If P_sat < P_threshold even at 60°C, cap there
    %%       → P_cond = P_sat(60°C), fluid operates in deep vacuum
    %%\
    %%  Flags:
    %%    A — P_sat ≥ P_threshold at 30°C (no vacuum issue)
    %%    B — P_sat < P_threshold at 30°C, reached threshold at T > 30°C
    %%    C — P_sat < P_threshold even at 60°C (capped, deep vacuum)
    %%    X — Entire sweep range falls outside fluid's valid domain
    %%\ 
    T_min_f = double(py.CoolProp.CoolProp.PropsSI('Tmin', fluid));
    locked = false;
    T_sat_cond = NaN;
    P_sat_cond = NaN;
    flag_cond  = '';

    for Tc_C = T_sweep_C
        Tc_K = Tc_C + 273.15;
        if Tc_K <= T_min_f || Tc_K >= Tc, continue; end

        P_sat_try = double(py.CoolProp.CoolProp.PropsSI('P','T',Tc_K,'Q',0,fluid));
        if P_sat_try >= P_threshold
            T_sat_cond = Tc_K;           % [K]
            P_sat_cond = P_sat_try;      % [Pa]
            if Tc_C == T_sweep_C(1), flag_cond = 'A';
            else,                    flag_cond = 'B'; end
            locked = true;
            break;
        end
    end

    if ~locked
        Tc_cap_K = T_sweep_C(end) + 273.15;
        if Tc_cap_K > T_min_f && Tc_cap_K < Tc
            T_sat_cond = Tc_cap_K;
            P_sat_cond = double(py.CoolProp.CoolProp.PropsSI('P','T',Tc_cap_K,'Q',0,fluid));
            flag_cond = 'C';
        else
            t_status{iFluid} = 'SKIP: T_sweep outside range';
            t_cflag{iFluid}  = 'X';
            continue;
        end
    end

    %% ---------- 冷却水温升 ----------
    dTc_actual = (T_sat_cond - 273.15) - dTcond_C - Tc_in_C;
    if dTc_actual < 1
        fprintf('  SKIP: %-18s — dTc_actual=%.1f°C\n', ...
            strrep(fluid,'REFPROP::',''), dTc_actual);
        t_status{iFluid} = sprintf('SKIP: dTc_actual=%.1f°C', dTc_actual);
        t_cflag{iFluid}  = flag_cond;
        continue;
    end

    dT_HX = IHE_key * dT_HX_IHE;    % 0 或 6 K

    if dTSC_key
        % T_sat_cond = T_sweep_C + 273.15;
        % dTc_actual = (T_sat_cond - 273.15) - dTcond_C - Tc_in_C;
        % P_sat_cond = double(py.CoolProp.CoolProp.PropsSI('P','T',T_sat_cond,'Q',0,fluid));
        P4         = P_sat_cond * (1 - dp_cond_des);
        T4         = T_sat_cond - dTsc;
        h4         = double(py.CoolProp.CoolProp.PropsSI('H','T',T4,'P',P4,fluid));
        s4         = double(py.CoolProp.CoolProp.PropsSI('S','T',T4,'P',P4,fluid));
        D4         = double(py.CoolProp.CoolProp.PropsSI('D','T',T4,'P',P4,fluid));
        ex4        = h4 - h0_wf - T0*(s4 - s0_wf);

        T3  = T_sat_cond;
        h3  = double(py.CoolProp.CoolProp.PropsSI('H','T',T3,'Q',1,fluid));
        s3  = double(py.CoolProp.CoolProp.PropsSI('S','T',T3,'Q',1,fluid));
        ex3 = h3 - h0_wf - T0*(s3 - s0_wf);

    else
        T4         = T_sat_cond;
        % P_sat_cond = double(py.CoolProp.CoolProp.PropsSI('P','T',T4,'Q',0,fluid));
        P4         = P_sat_cond * (1 - dp_cond_des);
        h4   = double(py.CoolProp.CoolProp.PropsSI('H','T',T4,'Q',0,fluid));
        s4   = double(py.CoolProp.CoolProp.PropsSI('S','T',T4,'Q',0,fluid));
        D4   = double(py.CoolProp.CoolProp.PropsSI('D','T',T4,'Q',0,fluid));
        ex4  = h4 - h0_wf - T0*(s4 - s0_wf);

        if IHE_key
            P2 = P4 / ((1 - dp_cond_des) * (1 - dp_rec_HS));
        else
            P2 = P4 / (1 - dp_cond_des);
        end
        T3  = double(py.CoolProp.CoolProp.PropsSI('T','P',P2,'Q',1,fluid));
        h3  = double(py.CoolProp.CoolProp.PropsSI('H','T',T3,'Q',1,fluid));
        s3  = double(py.CoolProp.CoolProp.PropsSI('S','T',T3,'Q',1,fluid));
        ex3 = h3 - h0_wf - T0*(s3 - s0_wf);
    end

    %% 蒸发温度扫描范围
    SR = 1;
    T_evap_low  = T4 + dT_HX + 10;
    T_evap_high = The_in_K - dTe_pp_C - Tsh_C - SR;
    if T_evap_high <= T_evap_low
        t_status{iFluid} = 'SKIP: T_evap range';
        continue;
    end

    Te_arr = linspace(T_evap_low, T_evap_high, n_evap);
    N = numel(Te_arr);

    %% 预分配
    Wnet_arr    = nan(1,N);
    Te_C_arr    = nan(1,N);
    T1_C_arr    = nan(1,N);
    T2_C_arr    = nan(1,N);
    P1_arr      = nan(1,N);
    P2_arr      = nan(1,N);
    P5_arr      = nan(1,N);
    Pe_sat_arr  = nan(1,N);
    eta_th_arr  = nan(1,N);
    eta_ex_arr  = nan(1,N);
    VFR_arr     = nan(1,N);
    m_f_arr     = nan(1,N);
    Q_IHE_arr   = nan(1,N);
    Q_total_arr = nan(1,N);
    C_PHE_arr   = nan(1,N);
    C_REC_arr   = nan(1,N);
    C_CND_arr   = nan(1,N);
    C_gen_arr   = nan(1,N);
    C_pmp_arr   = nan(1,N);
    C_turb_arr  = nan(1,N);
    C_total_arr = nan(1,N);
    C_spec_arr  = nan(1,N);
    
    n_skipped = 0;
    for a = 1:N
        Te = Te_arr(a);
        try
        if Te >= Tc - dTe_pp_C
            continue;
        end
        %% 蒸发压力
        Pe_sat = double(py.CoolProp.CoolProp.PropsSI('P','T',Te,'Q',1,fluid));

        P_evap_max =  0.95 * Pc;
        if Pe_sat > P_evap_max, continue; end

        P1     = Pe_sat * (1 - dp_sh);
        if IHE_key
            P5 = Pe_sat / (1 - dp_evap_wf) + dp_rec_CS;
        else
            P5 = Pe_sat / (1 - dp_evap_wf);
        end
        if P5     > P_evap_max, continue; end

        %% 状态 1：涡轮进口
        T1 = Te + Tsh_C;
        if T1 >= Tc, continue; end
        if Tsh_C == 0
            h1 = double(py.CoolProp.CoolProp.PropsSI('H','T',Te,'Q',1,fluid));
            s1 = double(py.CoolProp.CoolProp.PropsSI('S','T',Te,'Q',1,fluid));
            rho1=double(py.CoolProp.CoolProp.PropsSI('D','T',Te,'Q',1,fluid));
            v1 = 1/rho1;
        else
            h1 = double(py.CoolProp.CoolProp.PropsSI('H','T',T1,'P',P1,fluid));
            s1 = double(py.CoolProp.CoolProp.PropsSI('S','T',T1,'P',P1,fluid));
            rho1=double(py.CoolProp.CoolProp.PropsSI('D','T',T1,'P',P1,fluid));
            v1 = 1/rho1;
        end
        ex1 = h1 - h0_wf - T0*(s1 - s0_wf);

        %% 状态 2：涡轮出口
        if IHE_key
            P2 = P4 / ((1 - dp_cond_des) * (1 - dp_rec_HS));
        else
            P2 = P4 / (1 - dp_cond_des);
        end
        h2s = double(py.CoolProp.CoolProp.PropsSI('H','S',s1,'P',P2,fluid));
        D2s = double(py.CoolProp.CoolProp.PropsSI('D','S',s1,'P',P2,fluid));
        v2s = 1/D2s;
        h2  = h1 - eta_t*(h1 - h2s);
        T2  = double(py.CoolProp.CoolProp.PropsSI('T','H',h2,'P',P2,fluid));
        s2  = double(py.CoolProp.CoolProp.PropsSI('S','H',h2,'P',P2,fluid));
        rho2= double(py.CoolProp.CoolProp.PropsSI('D','H',h2,'P',P2,fluid));
        v2  = 1/rho2;
        ex2 = h2 - h0_wf - T0*(s2 - s0_wf);

        %% 状态 5：泵出口
        h5s = double(py.CoolProp.CoolProp.PropsSI('H','S',s4,'P',P5,fluid));
        h5  = h4 + (h5s - h4)/eta_p;
        T5  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5,'P',P5,fluid));
        s5  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5,'P',P5,fluid));
        ex5 = h5 - h0_wf - T0*(s5 - s0_wf);

        %% IHE 换热
        if IHE_key
            T2a  = T5 + dT_HX;
            if T2a >= T2, continue; end
            P2a  = P2 * (1 - dp_rec_HS);
            h2a  = double(py.CoolProp.CoolProp.PropsSI('H','T',T2a,'P',P2a,fluid));
            s2a  = double(py.CoolProp.CoolProp.PropsSI('S','T',T2a,'P',P2a,fluid));
            ex2a = h2a - h0_wf - T0*(s2a - s0_wf);
            h5a  = h5 + (h2 - h2a);
            P5a  = P5 - dp_rec_CS;
            T5a  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5a,'P',P5a,fluid));
            s5a  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5a,'P',P5a,fluid));
            ex5a = h5a - h0_wf - T0*(s5a - s0_wf);
        else
            h2a = h2;  s2a = s2;  T2a = T2;
            P2a = P2;  ex2a = ex2;
            h5a = h5;  s5a  = s5;  T5a = T5;
            P5a = P5;  ex5a = ex5;
        end

       %% 蒸发器夹点（二分法）
        Th_low  = T5a + dTe_pp_C;
        Th_high = T1;
        nhk     = 400;
        tol_pp  = 1e-4;
        Th_out  = (Th_low + Th_high)/2;

        % 预计算饱和边界（每个 Te 只算一次）
        h_sat_liq = double(py.CoolProp.CoolProp.PropsSI('H','P',P5a,'Q',0,fluid));
        T_sat_liq = double(py.CoolProp.CoolProp.PropsSI('T','P',P5a,'Q',0,fluid));

        for it = 1:60
            Th_out = 0.5*(Th_low + Th_high);
            Thk    = linspace(Th_out, The_in_K, nhk);
            h_fk   = ((Thk - Th_out)./(The_in_K - Th_out))*(h1 - h5a) + h5a;

            Tf_k = nan(size(h_fk));
            for kk = 1:numel(h_fk)
                if h_fk(kk) < h_sat_liq
                    T_est  = T5a + (h_fk(kk)-h5a)/(h_sat_liq-h5a)*(T_sat_liq-T5a);
                    h_chk  = double(py.CoolProp.CoolProp.PropsSI('H','T',T_est,'P',P5a,fluid));
                    cp_loc = double(py.CoolProp.CoolProp.PropsSI('C','T',T_est,'P',P5a,fluid));
                    Tf_k(kk) = T_est + (h_fk(kk) - h_chk)/cp_loc;
                else
                    Tf_k(kk) = double(py.CoolProp.CoolProp.PropsSI('T','H',h_fk(kk),'P',P5a,fluid));
                end
            end

            dTmin  = min(Thk - Tf_k);
            if abs(dTmin - dTe_pp_C) < tol_pp, break; end
            if dTmin > dTe_pp_C, Th_high = Th_out; else, Th_low = Th_out; end
        end
        Th_out_final = Th_out;

        %% 热源 Cp、流量、功率
        Cp_he  = double(py.CoolProp.CoolProp.PropsSI('C','T',0.5*(The_in_K+Th_out_final),'Q',0,'Water'));
        Q_total = m_he * Cp_he * (The_in_K - Th_out_final);
        m_f     = Q_total / (h1 - h5a);
        Q_IHE   = m_f * (h2 - h2a);

        if IHE_key
            Q_cnd = m_f * (h2a - h4);
        else
            Q_cnd = m_f * (h2 - h4);
        end

        W_t = m_f * (h1 - h2) * eta_m * eta_g;
        W_p = m_f * (h5 - h4);

        Tc_in_K = Tc_in_C + 273.15;
        Cp_co = double(py.CoolProp.CoolProp.PropsSI('C','T',Tc_in_K+0.5*dTc_actual,'P',P0,'Water'));
        m_co  = m_f*(h2a - h4)/(Cp_co*dTc_actual);
        W_co    = m_co * 9.81 * H_co / eta_p_co;

        if simply_parasitic
           Wnet = 0.9*(W_t - W_p);
        else
           Wnet = W_t - W_p - W_co;
        end
         %% ---- 跳过无效工况 ----
        if Wnet <= 0, continue; end

        %% 热效率
        eta_th = Wnet / (m_f*(h1 - h5a));

        %% 㶲效率
        h_hein  = double(py.CoolProp.CoolProp.PropsSI('H','T',The_in_K,'Q',0,'Water'));
        s_hein  = double(py.CoolProp.CoolProp.PropsSI('S','T',The_in_K,'Q',0,'Water'));
        ex_hein = h_hein - h0_hf - T0*(s_hein - s0_hf);

        h_heout  = double(py.CoolProp.CoolProp.PropsSI('H','T',Th_out_final,'Q',0,'Water'));
        s_heout  = double(py.CoolProp.CoolProp.PropsSI('S','T',Th_out_final,'Q',0,'Water'));
        ex_heout = h_heout - h0_hf - T0*(s_heout - s0_hf);

        I_t    = m_f*(ex1 - ex2) - W_t;
        I_p    = m_f*(ex4 - ex5) + W_p;
        I_evap = m_he*(ex_hein - ex_heout) + m_f*(ex5a - ex1);
        I_cnd  = m_f*(ex2a - ex4);

        if IHE_key
            I_IHX  = m_f*(ex2 + ex5 - ex2a - ex5a);
            I_loss = I_t + I_p + I_evap + I_cnd + I_IHX + W_co;
        else
            I_IHX  = 0;
            I_loss = I_t + I_p + I_evap + I_cnd + W_co;
        end
        eta_ex = Wnet/(m_he * ex_hein);

        %% volume flow ratio
        VFR = v2s/v1;

        %% size parameter (m)
        SP  = sqrt(m_f * v2)/(h1 - h2s)^0.25;

        %%==============================================
        %%          Evaporator Cost (分段 UA)
        %%==============================================
        %% ============= Evaporator =================
        C0_PHE    = 1746e3;
        UA0_PHE   = 4000e3;
        a1_PHE    = 0.03881;
        a2_PHE    = -0.11272;
        a3_PHE    = 0.08183;
        P1_bar    = P1/1e5;
        alpha_PHE = 10^(a1_PHE + a2_PHE*log10(P1_bar) + a3_PHE*(log10(P1_bar))^2);

        UA_PHE = 0;
        for j = 1:numel(Thk)-1
            dQ_j  = m_he * Cp_he * (Thk(j+1) - Thk(j));
            dT_lo = Thk(j)   - Tf_k(j);
            dT_hi = Thk(j+1) - Tf_k(j+1);
            dT_lo = max(dT_lo, 0.05);
            dT_hi = max(dT_hi, 0.05);
            if abs(dT_hi - dT_lo) < 0.01
                dTlm_j = 0.5*(dT_lo + dT_hi);
            else
                dTlm_j = (dT_hi - dT_lo) / log(dT_hi/dT_lo);
            end
            UA_PHE = UA_PHE + abs(dQ_j) / dTlm_j;
        end
        C_PHE = alpha_PHE * C0_PHE * (UA_PHE/UA0_PHE)^0.9;

        %% ============= Recuperator =================
        if IHE_key
           C0_REC    = 303e3;
           UA0_REC   = 650e3;
           a1_REC    = -0.00164;
           a2_REC    = -0.00627;
           a3_REC    = 0.0123;
           P2a_bar   = P2a/1e5;
           alpha_REC = 10^(a1_REC + a2_REC*log10(P2a_bar) + a3_REC*(log10(P2a_bar))^2);
           dTlm_REC  = ((T2 - T5a) - (T2a - T5))/log((T2 - T5a)/(T2a - T5));
           UA_REC    = Q_IHE/dTlm_REC;
           C_REC     = C0_REC * (UA_REC/UA0_REC)^0.9;
        else
           C_REC     = 0;
        end
        
        %% ====================================
        %%        冷凝器成本 (水冷 ATO) 
        %% ====================================
        Q_cond_kW = Q_cnd / 1e3;
        Q_unit_min_list = [28, 30, 60, 150, 150];
        Q_unit_max_list = [180, 200, 200, 450, 550];
        C_unit_list     = [2589.46, 2826.92, 2966.92, 3899.23, 5209.23];
        n_option = numel(Q_unit_max_list);
        N_unit_list  = nan(1, n_option);
        C_total_list = nan(1, n_option);
        for i = 1:n_option
             N_unit_list(i)  = ceil(Q_cond_kW / Q_unit_max_list(i));
             C_total_list(i) = N_unit_list(i) * C_unit_list(i);
        end
        [C_cond_USD, idx_best] = min(C_total_list);
        N_cond = N_unit_list(idx_best);

        %% ====================================
        %%            发电器成本 
        %% ====================================
        C0_gen = 233e3;  Wel_0_gen = 5000e3;
        C_gen  = C0_gen * (Wnet/Wel_0_gen)^0.67;

        %% ====================================
        %%            工质泵成本 
        %% ====================================
        C0_pmp = 17e3;  Wel_0_p = 200e3;
        C_pmp  = C0_pmp * (W_p/Wel_0_p)^0.67;

        %% Turbine
        C0_turb = 1435e3;  n0_turb = 2;  SP0_turb = 0.18;
        dh_max_stage = 65e3;
        if VFR > 4
            n_vfr = ceil(log(VFR) / log(4));
        else
            n_vfr = 1;
        end
        dh_is_total = h1 - h2s;
        n_dh   = ceil(dh_is_total / dh_max_stage);
        n_turb = max(n_vfr, n_dh);
        SP_stage = sqrt(m_f * v2) / ((dh_is_total / n_turb)^0.25);
        C_turb   = C0_turb * (n_turb/n0_turb)^0.5 * (SP_stage/SP0_turb)^1.1;

        %% Total & Specific Cost
        C_total = C_PHE + C_REC + C_cond_USD + C_gen + C_pmp + C_turb;
        C_spec  = C_total / (Wnet/1e3);

        %% ======== 存储 =========
        Te_C_arr(a)    = Te - 273.15;
        T1_C_arr(a)    = T1 - 273.15;
        T2_C_arr(a)    = T2 - 273.15;
        P1_arr(a)      = P1;
        P2_arr(a)      = P2;
        P5_arr(a)      = P5;
        Pe_sat_arr(a)  = Pe_sat;
        Wnet_arr(a)    = Wnet;
        eta_th_arr(a)  = eta_th;
        eta_ex_arr(a)  = eta_ex;
        VFR_arr(a)     = VFR;
        m_f_arr(a)     = m_f;
        Q_IHE_arr(a)   = Q_IHE;
        Q_total_arr(a) = Q_total;
        C_PHE_arr(a)   = C_PHE;
        C_REC_arr(a)   = C_REC;
        C_CND_arr(a)   = C_cond_USD;
        C_gen_arr(a)   = C_gen;
        C_pmp_arr(a)   = C_pmp;
        C_turb_arr(a)  = C_turb;
        C_total_arr(a) = C_total;
        C_spec_arr(a)  = C_spec;

        catch ME
        n_skipped = n_skipped + 1;
        fprintf('  [a=%3d] Te=%.1f°C SKIPPED: %s\n', a, Te-273.15, ME.message);
        continue;
        end

    end

    %% 最优点
    [Wmax, idx_opt] = max(Wnet_arr);
    if isnan(Wmax)
        t_status{iFluid} = 'SKIP: all NaN';
        continue;
    end

    %% =========== 存入汇总表（sliced）===========
     %% 存入汇总
        t_fluid{iFluid}   = fluid;
        t_Tc(iFluid)       = Tc;
        t_Pc(iFluid)       = Pc;
        t_MW(iFluid)       = double(py.CoolProp.CoolProp.PropsSI('molar_mass',fluid));
        t_ratio(iFluid)    = Tc / The_in_K;
        t_P4(iFluid)       = P4;
        t_T1(iFluid)       = T1_C_arr(idx_opt);
        t_Wnet(iFluid)     = Wmax / 1e3;
        t_eta_th(iFluid)   = eta_th_arr(idx_opt) * 100;
        t_eta_ex(iFluid)   = eta_ex_arr(idx_opt) * 100;
        t_C_spec(iFluid)   = C_spec_arr(idx_opt);
        t_C_total(iFluid)  = C_total_arr(idx_opt);
        t_VFR(iFluid)      = VFR_arr(idx_opt);
        t_Pe(iFluid)       = Pe_sat_arr(idx_opt);
        t_P5(iFluid)       = P5_arr(idx_opt);
        t_Tsel(iFluid)     = T_sat_cond - 273.15;
        t_Psel(iFluid)     = P_sat_cond;
        t_cflag{iFluid}    = flag_cond;
        t_status{iFluid}   = 'OK';

   catch ME                               
   t_status{iFluid} = ['ERROR: ' ME.message];
   end

end  % parfor
    %% ---- 拷贝进结构体 ----
    R(cfg).fluid   = t_fluid;    R(cfg).status  = t_status;
    R(cfg).cflag   = t_cflag;    R(cfg).T1      = t_T1;
    R(cfg).Tc      = t_Tc;       R(cfg).Pc      = t_Pc;
    R(cfg).MW      = t_MW;       R(cfg).ratio   = t_ratio;
    R(cfg).P4      = t_P4;       R(cfg).Wnet    = t_Wnet;
    R(cfg).eta_th  = t_eta_th;   R(cfg).eta_ex  = t_eta_ex;
    R(cfg).C_spec  = t_C_spec;   R(cfg).C_total = t_C_total;
    R(cfg).VFR     = t_VFR;      R(cfg).Pe      = t_Pe;
    R(cfg).P5      = t_P5;       R(cfg).Tsel    = t_Tsel;
    R(cfg).Psel    = t_Psel;
end % cfg loop %[output:group:9794bf56]

%% =========================================================
%%  状态报告
%% =========================================================
for cfg = 1:nCfg %[output:group:516704be]
    if R(cfg).IHE, lbl='With IHE'; else, lbl='No IHE'; end
    fprintf('\n====== Status Report (%s) ======\n', lbl); %[output:749e5187]
    for i = 1:nFluid
        if ~strcmp(R(cfg).status{i}, 'OK')
            fprintf('  [%2d] %-30s  %s\n', i, fluid_list{i}, R(cfg).status{i});
        end
    end
end %[output:group:516704be]

%% =========================================================
%%  汇总表
%% =========================================================
for cfg = 1:nCfg %[output:group:4ade231a]
    if R(cfg).IHE, lbl='With IHE'; else, lbl='No IHE'; end

    valid      = ~isnan(R(cfg).Wnet);
    idx_valid  = find(valid);
    [~, sort_order] = sort(R(cfg).P4(idx_valid), 'descend');
    idx_sorted = idx_valid(sort_order);

    fprintf('\n\n==================== SUMMARY (%s) ====================\n', lbl); %[output:5d9e50ab] %[output:610d9aec]
    fprintf('%4s  %-18s %8s %10s %8s %8s %8s %8s %8s %8s %8s %10s %10s\n', ... %[output:88507d80] %[output:177995c0]
        '#','Fluid','Tc/Tgeo','MW(g/mol)','P4(kPa)','Pe(MPa)', ... %[output:88507d80] %[output:177995c0]
        'T1(°C)','Wnet(kW)','eta_ex%','eta_th%','VFR','C_total($)','C_spec'); %[output:88507d80] %[output:177995c0]
    fprintf('%s\n', repmat('-',1,140)); %[output:8e3acce7] %[output:4dade21b]

    for n = 1:numel(idx_sorted)
        i = idx_sorted(n);
        shortName = strrep(R(cfg).fluid{i}, 'REFPROP::', '');
        fprintf('%4d  %-18s %8.3f %10.2f %8.1f %8.3f %8.1f %8.1f %8.2f %8.2f %8.1f %10.0f %10.0f\n', ... %[output:4c1f951b] %[output:37549a8f]
            n, shortName, ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).ratio(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).MW(i)*1e3, ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).P4(i)/1e3, ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).Pe(i)/1e6, ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).T1(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).Wnet(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).eta_ex(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).eta_th(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).VFR(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).C_total(i), ... %[output:4c1f951b] %[output:37549a8f]
            R(cfg).C_spec(i)); %[output:4c1f951b] %[output:37549a8f]
    end
end %[output:group:4ade231a]

%% ---- 分类定义 ----
cat_name   = {'Alkanes','Cyclic HC','HFC/HFO','CFC/HCFC','Siloxanes','Others'};
cat_color  = [0 0.45 0.74;  0.85 0.33 0.10;  0.47 0.67 0.19; ...
              0.64 0.08 0.18;  0.49 0.18 0.56;  0.30 0.30 0.30];
cat_marker = {'o','s','d','^','p','h'};

cat_map = containers.Map();
for f = {'Propane','Butane','Isobutane','Pentane','Isopentane','Hexane','Propylene', ...
         '1-Butene','cis-2-Butene','trans-2-Butene','Isobutene','Neopentane', ...
         'Isohexane','Heptane','Octane','Nonane','Decane'}
    cat_map(f{1}) = 1; end
for f = {'Cyclopentane','Cyclohexane','Benzene','Toluene'}
    cat_map(f{1}) = 2; end
for f = {'R134a','R245fa','R245ca','R365MFC','R236EA','R152a','R227ea', ...
         'R1234yf','R1234ze(E)','R218','R236fa','RC318','C4F10'}
    cat_map(f{1}) = 3; end
for f = {'R11','R113','R123'}
    cat_map(f{1}) = 4; end
for f = {'MM','MDM','MD2M','MD3M','MD4M','D4','D5','D6'}
    cat_map(f{1}) = 5; end
for f = {'Acetone'}
    cat_map(f{1}) = 6; end

%% ---- 图例构建函数 ----
    function h = make_legend(cat_name, cat_color, cat_marker)
        h = gobjects(numel(cat_name)+2, 1);
        for c = 1:numel(cat_name)
            h(c) = scatter(NaN,NaN,100, cat_color(c,:),'filled', ...
                cat_marker{c}, 'DisplayName',cat_name{c});
        end
        h(end-1) = scatter(NaN,NaN,80,[0 0 0],'filled','o','DisplayName','With IHE');
        h(end)   = scatter(NaN,NaN,80,[0 0 0],'o','LineWidth',1.2,'DisplayName','No IHE');
    end

%% ---- 通用绘制函数：分类颜色 + 实心/空心 ----
    function draw_points(R, nCfg, cat_map, cat_color, cat_marker, yField, yScale)
        for cfg = 1:nCfg
            v = find(~isnan(R(cfg).Wnet));
            for k = 1:numel(v)
                i = v(k);
                sn = strrep(R(cfg).fluid{i},'REFPROP::','');
                if cat_map.isKey(sn), c = cat_map(sn); else, c = 6; end
                xv = R(cfg).ratio(i);
                yv = R(cfg).(yField)(i) * yScale;
                if R(cfg).IHE
                    scatter(xv,yv,80, cat_color(c,:),'filled', ...
                        cat_marker{c},'HandleVisibility','off');
                else
                    scatter(xv,yv,60, cat_color(c,:), ...
                        cat_marker{c},'LineWidth',1.2,'HandleVisibility','off');
                end
            end
        end
    end

%% =========================================================
%%  散点图1：Total Cost vs Tc/Tgeo
%% =========================================================
figure('Name','Total Cost','Position',[100 100 900 550]);
hold on; box on; grid on;

h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'C_total', 1/1e3); %[output:3e18d23e]

xlabel('T_{crit} / T_{in,geo}');
ylabel('Total Cost  (k$)');
title(sprintf('Power Block Total Cost  |  T_{geo}=%g°C  |  m_{geo}=%g kg/s', ...
    The_in_C, m_he));

legend(h,'Location','best','FontSize',9);

set(gca,'YScale','log','FontSize',11);

%% =========================================================
%%  散点图2：C_spec vs Tc/Tgeo
%% =========================================================
figure('Name','Specific Cost','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'C_spec', 1); %[output:2a5f0db4]
xlabel('T_{crit} / T_{in,geo}'); ylabel('Specific Cost  ($/kW)');
title(sprintf('Specific Cost  |  T_{geo}=%g°C  |  m_{geo}=%g kg/s', The_in_C, m_he));
legend(h,'Location','northwest','FontSize',9); set(gca,'YScale','log','FontSize',11);

%% =========================================================
%%  散点图3：Wnet vs Tc/Tgeo
%% =========================================================
figure('Name','Wnet','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'Wnet', 1);
xlabel('T_{crit} / T_{in,geo}'); ylabel('W_{net}  (kW)');
title(sprintf('Net Power Output  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'FontSize',11);

%% =========================================================
%%  散点图4：eta_th vs Tc/Tgeo
%% =========================================================
figure('Name','eta_th','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'eta_th', 1);
xlabel('T_{crit} / T_{in,geo}'); ylabel('\eta_{th}  (%)');
title(sprintf('Thermal Efficiency  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'FontSize',11);

%% =========================================================
%%  散点图5：Exergy Efficiency vs Tc/Tgeo
%% =========================================================
figure('Name','eta_ex','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'eta_ex', 1);
xlabel('T_{crit} / T_{in,geo}'); ylabel('\eta_{ex}  (%)');
title(sprintf('Exergy Efficiency  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'FontSize',11);

%% =========================================================
%%  散点图6：VFR vs Tc/Tgeo
%% =========================================================
figure('Name','VFR','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'VFR', 1);
yline(8, 'r--', 'LineWidth',1.5, 'DisplayName','VFR = 8');
xlabel('T_{crit} / T_{in,geo}'); ylabel('VFR');
title(sprintf('Volume Flow Ratio  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'YScale','log','FontSize',11);

%% =========================================================
%%  散点图7：Pe vs Tc/Tgeo
%% =========================================================
figure('Name','Pe','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'Pe', 1/1e6);
yline(2.0, 'r--', 'LineWidth',1.5, 'DisplayName','2 MPa ref');
xlabel('T_{crit} / T_{in,geo}'); ylabel('P_{e,sat}  (MPa)');
title(sprintf('Optimal Evaporation Pressure  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'FontSize',11);

%% =========================================================
%%  散点图8：P5 vs Tc/Tgeo
%% =========================================================
figure('Name','P5','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'P5', 1/1e6);
yline(2.0, 'r--', 'LineWidth',1.5, 'DisplayName','2 MPa ref');
xlabel('T_{crit} / T_{in,geo}'); ylabel('P_5  (MPa)');
title(sprintf('Max Pressure  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','best','FontSize',9); set(gca,'FontSize',11);

%% =========================================================
%%  散点图9：冷凝压力 vs Tc/Tgeo
%% =========================================================
figure('Name','Pcond','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'Psel', 1/1e3);
yline(P_threshold/1e3, 'r--', 'LineWidth',1.5, ...
    'DisplayName',sprintf('P_{min} = %.0f kPa', P_threshold/1e3));
xlabel('T_{crit} / T_{in,geo}'); ylabel('P_{cond,sat}  (kPa)');
title(sprintf('Condensing Pressure  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','southwest','FontSize',9); set(gca,'YScale','log','FontSize',11);

%% =========================================================
%%  散点图10：冷凝温度 vs Tc/Tgeo
%% =========================================================
figure('Name','Tcond','Position',[100 100 900 550]);
hold on; box on; grid on;
h = make_legend(cat_name, cat_color, cat_marker);
draw_points(R, nCfg, cat_map, cat_color, cat_marker, 'Tsel', 1);
yline(T_sweep_C(end), 'r--', 'LineWidth',1.5, ...
    'DisplayName',sprintf('T_{max} = %d°C', T_sweep_C(end)));
yline(T_sweep_C(1), 'b:', 'LineWidth',1.2, ...
    'DisplayName',sprintf('T_{start} = %d°C', T_sweep_C(1)));
xlabel('T_{crit} / T_{in,geo}'); ylabel('T_{cond,sat}  (°C)');
title(sprintf('Condensing Temperature  |  T_{geo}=%g°C', The_in_C));
legend(h,'Location','northwest','FontSize',9); set(gca,'FontSize',11);

%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"onright","rightPanelPercent":48.1}
%---
%[output:4bd918db]
%   data: {"dataType":"text","outputData":{"text":"\n===== Running config 1\/2: IHE = 1 =====\n","truncated":false}}
%---
%[output:87a0bc10]
%   data: {"dataType":"warning","outputData":{"text":"警告: 临时变量 'Thk' 将在 parfor 循环的每次迭代开始时被清除。如果在设置 'Thk' 之前就使用它，将出现运行时错误。有关详细信息，请参阅 <a href=\"matlab: helpview([docroot '\/parallel-computing\/distcomp_ug.map'],'MIR_ERROR_UNINITIALIZED_TEMPORARY_VARIABLE')\">MATLAB 中的并行 for 循环，“未初始化的临时变量”<\/a>。"}}
%---
%[output:8d030b02]
%   data: {"dataType":"warning","outputData":{"text":"警告: 临时变量 'Tf_k' 将在 parfor 循环的每次迭代开始时被清除。如果在设置 'Tf_k' 之前就使用它，将出现运行时错误。有关详细信息，请参阅 <a href=\"matlab: helpview([docroot '\/parallel-computing\/distcomp_ug.map'],'MIR_ERROR_UNINITIALIZED_TEMPORARY_VARIABLE')\">MATLAB 中的并行 for 循环，“未初始化的临时变量”<\/a>。"}}
%---
%[output:581907f4]
%   data: {"dataType":"text","outputData":{"text":"  [a=192] Te=159.3°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19145 K, Tmin = 219.700 K; Density above upper limit: D = 9.69112 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298255.3647,\"P\",178777.9673,\"REFPROP::Nonane\")\n  [a=193] Te=159.8°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19144 K, Tmin = 219.700 K; Density above upper limit: D = 9.69113 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298251.9522,\"P\",180716.7673,\"REFPROP::Nonane\")\n  [a=194] Te=160.4°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19143 K, Tmin = 219.700 K; Density above upper limit: D = 9.69113 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298248.4997,\"P\",182678.2719,\"REFPROP::Nonane\")\n  [a=195] Te=161.0°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19142 K, Tmin = 219.700 K; Density above upper limit: D = 9.69114 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298245.007,\"P\",184662.6627,\"REFPROP::Nonane\")\n  [a=196] Te=161.6°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19141 K, Tmin = 219.700 K; Density above upper limit: D = 9.69114 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298241.4737,\"P\",186670.1217,\"REFPROP::Nonane\")\n  [a=197] Te=162.2°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19140 K, Tmin = 219.700 K; Density above upper limit: D = 9.69114 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298237.8995,\"P\",188700.8319,\"REFPROP::Nonane\")\n  [a=198] Te=162.8°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19138 K, Tmin = 219.700 K; Density above upper limit: D = 9.69115 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298234.284,\"P\",190754.9766,\"REFPROP::Nonane\")\n  [a=199] Te=163.4°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19137 K, Tmin = 219.700 K; Density above upper limit: D = 9.69115 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298230.627,\"P\",192832.7399,\"REFPROP::Nonane\")\n  [a=200] Te=164.0°C SKIPPED: Python 错误 ValueError: HmolarPmolar: [PHFLSH error 3] One or more inputs are out of range; Temperature below triple-point or minimum temperature: T = 3.19136 K, Tmin = 219.700 K; Density above upper limit: D = 9.69116 mol\/L, Dmax = 6.06000 mol\/L.                                              : PropsSI(\"T\",\"H\",-298226.928,\"P\",194934.3067,\"REFPROP::Nonane\")\n","truncated":false}}
%---
%[output:44ed67ac]
%   data: {"dataType":"text","outputData":{"text":"\n===== Running config 2\/2: IHE = 0 =====\n","truncated":false}}
%---
%[output:749e5187]
%   data: {"dataType":"text","outputData":{"text":"\n====== Status Report (With IHE) ======\n\n====== Status Report (No IHE) ======\n","truncated":false}}
%---
%[output:5d9e50ab]
%   data: {"dataType":"text","outputData":{"text":"\n\n==================== SUMMARY (With IHE) ====================\n","truncated":false}}
%---
%[output:88507d80]
%   data: {"dataType":"text","outputData":{"text":"   #  Fluid               Tc\/Tgeo  MW(g\/mol)  P4(kPa)  Pe(MPa)   T1(°C) Wnet(kW)  eta_ex%  eta_th%      VFR C_total($)     C_spec\n","truncated":false}}
%---
%[output:8e3acce7]
%   data: {"dataType":"text","outputData":{"text":"--------------------------------------------------------------------------------------------------------------------------------------------\n","truncated":false}}
%---
%[output:4c1f951b]
%   data: {"dataType":"text","outputData":{"text":"   1  Propylene             0.804      42.08   1291.9    3.764     90.6   5834.1    28.01     6.32      3.0    5340230        915\n   2  Propane               0.816      44.10   1068.2    3.509     96.1   6468.2    31.06     7.24      3.5    5611734        868\n   3  R218                  0.761     188.02    980.4    2.105     71.6   3465.2    16.64     4.08      2.5    5474166       1580\n   4  R1234yf               0.812     114.04    775.7    2.749     94.3   6277.7    30.14     7.31      4.0    6828223       1088\n   5  R134a                 0.826     102.03    762.5    3.314    101.0   7110.8    34.14     7.91      4.7    7371081       1037\n   6  R152a                 0.853      66.05    682.9    3.239    105.9   7614.4    36.56     8.56      4.7    7106277        933\n   7  R1234ze(E)            0.844     114.04    572.5    2.968    109.0   7816.4    37.53     9.14      5.9    7981746       1021\n   8  R227ea                0.827     170.03    523.1    2.379    101.7   6862.2    32.95     8.54      5.5    7461650       1087\n   9  Isobutane             0.900      58.12    400.7    3.044    134.2   8749.6    42.01    12.47      9.0    7227355        826\n  10  RC318                 0.857     200.04    361.9    2.275    115.1   7755.0    37.24    10.40      7.9    8190727       1056\n  11  Isobutene             0.923      56.11    350.3    3.083    139.1   8230.1    39.52    13.03      9.9    5996391        729\n  12  1-Butene              0.925      56.11    341.5    2.797    134.8   8070.2    38.75    12.72      8.9    5788174        717\n  13  R236fa                0.878     152.04    317.2    2.592    124.3   8796.7    42.24    11.36      9.8    9092115       1034\n  14  C4F10                 0.853     238.03    309.6    1.873    112.7   7232.5    34.73    10.23      7.8    8408499       1163\n  15  Butane                0.938      58.12    280.6    2.160    128.6   7954.9    38.20    12.65      8.2    6007923        755\n  16  trans-2-Butene        0.946      56.11    270.6    2.050    126.2   7747.5    37.20    12.33      7.7    5682392        733\n  17  cis-2-Butene          0.962      56.11    247.8    1.827    123.1   7586.8    36.43    12.03      7.2    5604472        739\n  18  R236EA                0.910     152.04    241.9    2.819    139.1   8816.4    42.34    13.15     14.1    8156231        925\n  19  Neopentane            0.957      72.15    198.6    1.520    126.2   7872.0    37.80    12.83      8.3    6867777        872\n  20  R245fa                0.942     134.05    176.3    1.855    128.0   8043.6    38.62    12.58     11.0    7105334        883\n  21  R11                   1.040     137.37    124.7    0.991    118.8   7139.0    34.28    11.92      6.9    7124674        998\n  22  R245ca                0.988     134.05    120.0    1.245    123.1   7668.1    36.82    12.47     10.2    7437550        970\n  23  R123                  1.008     152.93    108.5    0.990    120.7   7446.3    35.76    12.21      8.6    7791658       1046\n  24  Isopentane            1.016      72.15    108.1    0.914    121.3   7481.4    35.92    12.65      8.3    7183875        960\n  25  Pentane               1.037      72.15     81.2    0.729    119.4   7404.0    35.55    12.49      8.6    7624087       1030\n  26  R365MFC               1.015     148.07     68.5    0.764    121.3   7543.5    36.22    12.64     10.9    8991896       1192\n  27  R113                  1.075     187.38     53.8    0.513    117.0   7289.4    35.00    12.21      8.7   10268444       1409\n  28  Cyclopentane          1.129      70.13     50.9    0.497    117.6   7088.3    34.04    12.30      8.4    8106976       1144\n  29  Acetone               1.121      58.08     37.6    0.431    115.8   6933.6    33.29    11.62      9.2    8261847       1192\n  30  Isohexane             1.098      86.18     34.2    0.381    118.8   7301.4    35.06    12.69     10.4   10177521       1394\n  31  Hexane                1.121      86.18     24.7    0.298    117.6   7264.6    34.88    12.55     11.1   11287073       1554\n  32  Cyclohexane           1.222      84.16     16.1    0.210    117.0   7088.9    34.04    12.49     11.2   12689013       1790\n  33  Benzene               1.240      78.11     15.8    0.207    115.1   6939.8    33.32    11.95     10.5   12280145       1770\n  34  Heptane               1.192     100.20      7.7    0.130    117.0   7201.6    34.58    12.60     15.0   17848836       2478\n  35  MM                    1.145     162.38      7.1    0.128    118.8   7274.0    34.93    12.78     16.9   27671287       3804\n  36  Toluene               1.306      92.14      4.8    0.088    115.8   6969.6    33.47    12.28     14.8   20569775       2951\n  37  Octane                1.255     114.23      2.4    0.059    117.0   7166.2    34.41    12.69     21.1   39194036       5469\n  38  MDM                   1.248     236.53      1.0    0.028    119.7   6652.5    31.94    12.33     24.7   67858649      10200\n  39  Decane                1.363     142.28      1.0    0.017    125.2   5004.3    24.03    10.73     14.8   42377517       8468\n  40  D4                    1.294     296.62      1.0    0.017    126.7   4711.9    22.63    10.26     15.3   50570531      10733\n  41  Nonane                1.312     128.26      1.0    0.028    117.7   6903.1    33.15    12.57     24.4   59851250       8670\n  42  MD2M                  1.323     310.69      0.6    0.010    128.7   4325.2    20.77     9.89     15.8   64581297      14932\n  43  D5                    1.364     370.77      0.3    0.006    128.7   4325.9    20.77     9.85     19.6  130039503      30061\n  44  MD3M                  1.388     384.84      0.1    0.003    129.2   4312.1    20.71     9.96     25.5  203694531      47238\n  45  D6                    1.425     444.92      0.1    0.002    129.6   4279.3    20.55    10.05     28.9  280887561      65639\n  46  MD4M                  1.441     458.99      0.0    0.001    129.2   4317.7    20.73     9.94     42.5  477897481     110683\n","truncated":false}}
%---
%[output:610d9aec]
%   data: {"dataType":"text","outputData":{"text":"\n\n==================== SUMMARY (No IHE) ====================\n","truncated":false}}
%---
%[output:177995c0]
%   data: {"dataType":"text","outputData":{"text":"   #  Fluid               Tc\/Tgeo  MW(g\/mol)  P4(kPa)  Pe(MPa)   T1(°C) Wnet(kW)  eta_ex%  eta_th%      VFR C_total($)     C_spec\n","truncated":false}}
%---
%[output:4dade21b]
%   data: {"dataType":"text","outputData":{"text":"--------------------------------------------------------------------------------------------------------------------------------------------\n","truncated":false}}
%---
%[output:37549a8f]
%   data: {"dataType":"text","outputData":{"text":"   1  Propylene             0.804      42.08   1291.9    3.792     91.0   6058.7    29.09     6.53      3.1    5358037        884\n   2  Propane               0.816      44.10   1068.2    3.511     96.2   6614.1    31.76     7.12      3.6    5710332        863\n   3  R218                  0.761     188.02    980.4    2.111     71.7   3224.0    15.48     3.44      2.5    4787652       1485\n   4  R1234yf               0.812     114.04    775.7    2.746     94.2   6263.2    30.07     6.71      4.1    6771077       1081\n   5  R134a                 0.826     102.03    762.5    3.289    100.7   7198.9    34.57     7.72      4.8    7469252       1038\n   6  R152a                 0.853      66.05    682.9    3.706    112.9   8192.2    39.34     9.27      5.7    7311922        893\n   7  R1234ze(E)            0.844     114.04    572.5    2.969    109.0   7866.7    37.77     8.45      6.0    8260865       1050\n   8  R227ea                0.827     170.03    523.1    2.362    101.3   6619.5    31.79     7.08      5.5    7405903       1119\n   9  Isobutane             0.900      58.12    400.7    3.043    134.1   8708.6    41.82    10.69      9.2    7042461        809\n  10  RC318                 0.857     200.04    361.9    2.260    114.8   7462.9    35.84     7.97      7.9    8592602       1151\n  11  Isobutene             0.923      56.11    350.3    3.060    138.6   8223.2    39.49    11.55     10.0    5790037        704\n  12  1-Butene              0.925      56.11    341.5    2.797    134.8   8077.0    38.78    11.45      9.1    5596544        693\n  13  R236fa                0.878     152.04    317.2    2.599    124.5   8738.1    41.96     9.64     10.0    9292067       1063\n  14  C4F10                 0.853     238.03    309.6    1.881    112.9   6613.3    31.76     7.05      8.0    8274193       1251\n  15  Butane                0.938      58.12    280.6    2.173    129.0   7920.3    38.03    10.90      8.5    5775400        729\n  16  trans-2-Butene        0.946      56.11    270.6    2.035    125.8   7752.2    37.22    11.06      7.8    5504664        710\n  17  cis-2-Butene          0.962      56.11    247.8    1.851    123.8   7606.7    36.53    11.14      7.4    5416814        712\n  18  R236EA                0.910     152.04    241.9    2.831    139.3   8720.1    41.87    10.85     14.5    7978189        915\n  19  Neopentane            0.957      72.15    198.6    1.509    125.8   7760.5    37.26    10.11      8.3    6643293        856\n  20  R245fa                0.942     134.05    176.3    1.916    129.6   7996.7    38.40    10.99     11.6    6864863        858\n  21  R11                   1.040     137.37    124.7    0.962    117.4   7162.2    34.39    11.12      6.9    7079824        989\n  22  R245ca                0.988     134.05    120.0    1.247    123.2   7609.2    36.54    10.67     10.4    7255996        954\n  23  R123                  1.008     152.93    108.5    0.962    119.3   7434.8    35.70    10.78      8.5    7718547       1038\n  24  Isopentane            1.016      72.15    108.1    0.878    119.3   7403.0    35.55    10.26      8.1    7050645        952\n  25  Pentane               1.037      72.15     81.2    0.737    120.0   7331.9    35.21    10.51      8.9    7364491       1004\n  26  R365MFC               1.015     148.07     68.5    0.741    120.0   7446.3    35.76    10.18     10.8    8876224       1192\n  27  R113                  1.075     187.38     53.8    0.525    118.0   7239.1    34.76    10.60      9.1    9999691       1381\n  28  Cyclopentane          1.129      70.13     50.9    0.495    117.4   7092.6    34.06    11.29      8.5    8004112       1129\n  29  Acetone               1.121      58.08     37.6    0.421    114.8   6976.1    33.50    11.27      9.2    8291596       1189\n  30  Isohexane             1.098      86.18     34.2    0.374    118.0   7195.4    34.55    10.22     10.4   10008492       1391\n  31  Hexane                1.121      86.18     24.7    0.301    118.0   7169.5    34.43    10.39     11.4   11035135       1539\n  32  Cyclohexane           1.222      84.16     16.1    0.208    116.8   7059.9    33.90    11.08     11.3   12605204       1785\n  33  Benzene               1.240      78.11     15.8    0.201    114.2   6958.5    33.41    11.25     10.4   12359732       1776\n  34  Heptane               1.192     100.20      7.7    0.126    116.1   7094.3    34.07    10.24     14.9   17826347       2513\n  35  MM                    1.145     162.38      7.1    0.123    117.4   7063.5    33.92     9.18     16.6   27877658       3947\n  36  Toluene               1.306      92.14      4.8    0.086    114.8   6962.3    33.43    11.27     14.7   20754316       2981\n  37  Octane                1.255     114.23      2.4    0.056    115.5   7049.9    33.85    10.18     20.5   39747425       5638\n  38  MDM                   1.248     236.53      1.0    0.027    118.7   6561.0    31.50     8.83     24.3   68708677      10472\n  39  Decane                1.363     142.28      1.0    0.017    124.9   5009.5    24.06     8.82     15.0   42639101       8512\n  40  D4                    1.294     296.62      1.0    0.018    128.4   4697.0    22.55     7.61     16.6   67042750      14274\n  41  Nonane                1.312     128.26      1.0    0.026    116.1   6850.1    32.89    10.15     23.5   60986379       8903\n  42  MD2M                  1.323     310.69      0.6    0.010    129.2   4315.7    20.72     7.18     16.4   87135088      20190\n  43  D5                    1.364     370.77      0.3    0.006    129.7   4310.9    20.70     7.05     20.8  129345346      30004\n  44  MD3M                  1.388     384.84      0.1    0.003    129.7   4293.8    20.62     7.05     26.6  203855519      47476\n  45  D6                    1.425     444.92      0.1    0.002    129.7   4255.6    20.43     6.95     29.5  282688091      66428\n  46  MD4M                  1.441     458.99      0.0    0.001    128.2   4292.3    20.61     6.87     41.3  487240156     113514\n","truncated":false}}
%---
%[output:3e18d23e]
%   data: {"dataType":"warning","outputData":{"text":"警告: 仅使用复数数据的实部。"}}
%---
%[output:2a5f0db4]
%   data: {"dataType":"warning","outputData":{"text":"警告: 仅使用复数数据的实部。"}}
%---

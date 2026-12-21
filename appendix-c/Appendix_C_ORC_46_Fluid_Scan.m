% =========================================================================
%  Unified ORC — Subcritical + Supercritical  |  46-fluid batch screening
%  ◆ Outer loops:  fluid (46)  ->  IHE config (-IHE / +IHE)
%  ◆ Brine inlet temperature sweep
%  ◆ Pressure sweep P_low -> Pe_mult_max*Pc, auto sub/super branching
%  ◆ Per brine temperature: ONE global optimum point (max Wnet over
%    subcritical + supercritical combined)
%  ◆ Records Wnet / eta_th / eta_ex / specific cost  ->  long-format table -> CSV
%  ◆ Full Astolfi cost model (both branches) | air_cool_key toggle (水冷/风冷)
%
%  Appendix C of the CSULB thesis, Tables 36–52.
%  Run the entire file with Parallel Computing Toolbox and a MATLAB pyenv
%  that can access CoolProp and the REFPROP backend.
%  The script prints the output directory and keeps ResultsTable in the workspace.
% =========================================================================
clc; clear; close all;

%% ---------- 健壮性开关 ----------
pool_profile         = 'LocalProfile1';  % 首选并行配置；不存在时自动回退
n_workers            = 4;
reset_pool_per_fluid = true;             % true=每工质重建并行池(隔离REFPROP污染,最稳,稍慢)
reset_pyenv_per_fluid= true;             % true=每工质重置客户端Python环境

%% =========================================================
%%  46 工质列表
%% =========================================================
fluid_list = {
 'REFPROP::Propane'; 'REFPROP::Pentane'; 'REFPROP::Isopentane';
 'REFPROP::Cyclopentane'; 'REFPROP::Butane'; 'REFPROP::Isobutane';
 'REFPROP::Hexane'; 'REFPROP::Cyclohexane'; 'REFPROP::Propylene';
 'REFPROP::Benzene'; 'REFPROP::Toluene'; 'REFPROP::Acetone';
 'REFPROP::R11'; 'REFPROP::R113'; 'REFPROP::R123';
 'REFPROP::R134a'; 'REFPROP::R245fa'; 'REFPROP::R245ca';
 'REFPROP::R365MFC'; 'REFPROP::R236EA'; 'REFPROP::R152a';
 'REFPROP::R227ea'; 'REFPROP::R1234yf'; 'REFPROP::R1234ze(E)';
 'REFPROP::MDM'; 'REFPROP::MD2M'; 'REFPROP::MD3M';
 'REFPROP::MD4M'; 'REFPROP::MM'; 'REFPROP::D4';
 'REFPROP::D5'; 'REFPROP::D6';
 'REFPROP::1-Butene'; 'REFPROP::cis-2-Butene'; 'REFPROP::trans-2-Butene';
 'REFPROP::Isobutene'; 'REFPROP::Neopentane'; 'REFPROP::Isohexane';
 'REFPROP::Heptane'; 'REFPROP::Octane'; 'REFPROP::Nonane';
 'REFPROP::Decane'; 'REFPROP::R218'; 'REFPROP::R236fa';
 'REFPROP::RC318'; 'REFPROP::C4F10';
};
nFluid      = numel(fluid_list);
IHE_options = [false, true];        % -IHE 与 +IHE 双配置

%% =========================================================
%%  公共边界条件
%% =========================================================
Tsh_C       = 10;              % 亚临界过热度 [K]
dT_hot_end  = 5;               % 超临界 heater hot-end approach [K]
dTe_pp_C    = 5;               % 内部夹点温差 [K]
P_threshold = 1e3;             % 最低冷凝压力 1 kPa
dTsc        = 4;               % 默认过冷度 [K]（风冷覆盖为 2 K）
eta_p       = 0.80;
eta_m       = 0.98;
eta_g       = 0.98;
eta_t       = 0.75;
T0          = 20 + 273.15;     % 死态温度 [K]
P0          = 0.1e6;           % 死态压力 [Pa]
m_he        = 150;             % 热源质量流量 [kg/s]

The_in_C_arr = 80:10:240;      % brine 进口温度扫描 [°C]

%% ---------- 开关设定 ----------
dp_key           = true;
dTSC_key         = true;
simply_parasitic = false;
% 注意：IHE_key / ihe_lbl 现在由下面的配置循环设定，此处不再定义

%% ◆ 冷却方式开关 + 参数 =========================================
air_cool_key = false;   % true = 风冷 ; false = 水冷

%  ----- 水冷参数 -----
T_sweep_C   = 30:1:60;
dTcond_C    = 5;
Tc_in_C     = T0 - 273.15;
eta_p_co    = 0.80;
H_co        = 20;

%  ----- 风冷参数 -----
dTa_C_sweep = 10:1:20;
dTcond_air  = 0.5;
eta_fan     = 0.65;
C0_cnd_air  = 716e3;
A0_cnd_air  = 3563;

if air_cool_key
    dTsc = 2;
end

%% ---------- 压降设定 ----------
if dp_key
    dp_evap_wf  = 0.02;
    dp_evap_hs  = 0.00;
    dp_cond_cs  = 0.00;
    if Tsh_C == 0
       dp_sh    = 0;
    else
    dp_sh       = 0.01;
    end
    dp_sp       = 0.05;
    dp_cond_des = 0.01;
    dp_rec_CS   = 50e3;        % [Pa]
    dp_rec_HS   = 0.02;
else
    dp_evap_wf  = 0;  dp_evap_hs  = 0;
    dp_cond_des = 0;  dp_cond_cs  = 0;
    dp_sh       = 0;  dp_sp       = 0;
    dp_rec_CS   = 0;  dp_rec_HS = 0;
end

%% ---------- IHE 最小温差 ----------
dT_HX_IHE = 6;

%% ---------- 压力扫描参数 ----------
n_P          = 100;
Pe_mult_max  = 2.0;

%% ---------- 亚/超临界死区 ----------
sub_cap   = 0.95;
sup_floor = 1.05;

%% ---------- 运行环境和 CSV 保存目录 ----------
if exist('gcp', 'file') == 0 || exist('parpool', 'file') == 0
    error('AppendixC:ParallelToolboxMissing', ...
        '此脚本需要 MATLAB Parallel Computing Toolbox 执行 parfor。');
end

try
    probe_pressure = double(py.CoolProp.CoolProp.PropsSI('Pcrit', fluid_list{1}));
    if ~isfinite(probe_pressure) || probe_pressure <= 0
        error('AppendixC:InvalidReferencePressure', 'REFPROP 返回了无效的临界压力。');
    end
catch ME
    error('AppendixC:REFPROPUnavailable', ...
        ['无法通过 CoolProp 调用 REFPROP。请检查 MATLAB 的 pyenv、CoolProp 安装和 REFPROP 配置。\n' ...
         '底层错误 %s'], ME.message);
end

% 如需指定其他位置，修改 output_root。每次运行创建独立的子目录。
output_root = fullfile(fileparts(mfilename('fullpath')), 'Appendix_C_results');
output_dir = create_run_output_dir(output_root);
partial_csv = fullfile(output_dir, 'ORC_screening_results_partial.csv');
final_csv = fullfile(output_dir, 'ORC_screening_results.csv');
fprintf('\n结果保存目录 %s\n', output_dir);

% 保留原版按工质重建并行池的设置，首次压力扫描时按需启动。
if ~reset_pool_per_fluid
    ensure_pool(pool_profile, n_workers);
end

%% =========================================================
%%  结果存储（长表格式：每行 = 一个 brine 温度的全局最优点）
%% =========================================================
if air_cool_key, cool_lbl = 'Air-cooled'; else, cool_lbl = 'Water-cooled'; end
n_T = numel(The_in_C_arr);

maxRows  = nFluid * numel(IHE_options) * n_T;   % 每个 brine 温度一个全局最优点
R_Fluid  = strings(maxRows,1);  R_Config = strings(maxRows,1);
R_Mode   = strings(maxRows,1);  R_Tbrine = nan(maxRows,1);
R_P      = nan(maxRows,1);      R_T1     = nan(maxRows,1);
R_Wnet   = nan(maxRows,1);      R_etath  = nan(maxRows,1);
R_etaex  = nan(maxRows,1);      R_Cspec  = nan(maxRows,1);
row = 0;

%% =========================================================
%%  工质循环
%% =========================================================
for f_idx = 1:nFluid
    fluid      = fluid_list{f_idx};
    fluid_name = strrep(fluid, 'REFPROP::', '');
    fprintf('\n========== [%d/%d] %s ==========\n', f_idx, nFluid, fluid_name);

    %% ---------- 每工质前隔离：重建并行池 + 重置Python环境 ----------
    %  跨46工质复用持久 worker 是 REFPROP 状态污染/段错误的根源(如 1-Butene)。
    %  删除池 -> 下个 t_idx 在干净的全新 worker 上重建；客户端 pyenv 一并刷新。
    if reset_pool_per_fluid
        current_pool = gcp('nocreate');
        if ~isempty(current_pool) && isvalid(current_pool)
            delete(current_pool);
        end
    end
    if reset_pyenv_per_fluid
        try, terminate(pyenv); catch, end   % OutOfProcess 时生效；InProcess 时静默跳过
    end

    %% ---------- 临界参数 + 死态 + 冷凝 + State4（与 IHE / brine 无关，每工质一次）----------
    try
        py.CoolProp.CoolProp.set_reference_state(fluid, 'DEF');
        Pc      = double(py.CoolProp.CoolProp.PropsSI('Pcrit', fluid));
        Tc      = double(py.CoolProp.CoolProp.PropsSI('Tcrit', fluid));
        T_min_f = double(py.CoolProp.CoolProp.PropsSI('Tmin',  fluid));
        fprintf('  Tc=%.1f°C | Pc=%.3f MPa\n', Tc-273.15, Pc/1e6);

        %% ---- 死态性质 ----
        h0_hf = double(py.CoolProp.CoolProp.PropsSI('H','T',T0,'P',P0,'Water'));
        s0_hf = double(py.CoolProp.CoolProp.PropsSI('S','T',T0,'P',P0,'Water'));

        T0_wf = T0;
        if T0 < T_min_f + 1, T0_wf = T_min_f + 1; end
        h0_wf = double(py.CoolProp.CoolProp.PropsSI('H','T',T0_wf,'P',P0,fluid));
        s0_wf = double(py.CoolProp.CoolProp.PropsSI('S','T',T0_wf,'P',P0,fluid));

        %% ---- 冷凝条件（与 brine 温度无关，只算一次）----
        locked = false;  T_sat_cond = NaN;  P_sat_cond = NaN;
        flag_cond = '';   dTa_locked = NaN;
        U_cnd = NaN;  WS_cnd = NaN;

        if air_cool_key
            for dTa_C = dTa_C_sweep
                T_sat_try = T0 + dTa_C;
                if T_sat_try <= T_min_f || T_sat_try >= Tc, continue; end
                P_sat_try = double(py.CoolProp.CoolProp.PropsSI('P','T',T_sat_try,'Q',0,fluid));
                if P_sat_try >= P_threshold
                    T_sat_cond = T_sat_try;  P_sat_cond = P_sat_try;
                    dTa_locked = dTa_C;
                    if dTa_C == dTa_C_sweep(1), flag_cond='A'; else, flag_cond='B'; end
                    locked = true;  break;
                end
            end
            if ~locked
                dTa_cap = dTa_C_sweep(end);  T_sat_cap = T0 + dTa_cap;
                if T_sat_cap > T_min_f && T_sat_cap < Tc
                    T_sat_cond = T_sat_cap;
                    P_sat_cond = double(py.CoolProp.CoolProp.PropsSI('P','T',T_sat_cap,'Q',0,fluid));
                    dTa_locked = dTa_cap;  flag_cond = 'C';
                else
                    error('dTa_sweep outside range');
                end
            end
            delta_cnd = dTcond_air / (dTa_locked - dTsc);
            U_cnd     = -9.8e3*delta_cnd^2 + 3.61e3*delta_cnd + 9.72e2;
            WS_cnd    =  8.92*delta_cnd^2   + 3.32e-1*delta_cnd + 1.14e-2;
        else
            for Tc_sweep_C = T_sweep_C
                Tc_sweep_K = Tc_sweep_C + 273.15;
                if Tc_sweep_K <= T_min_f || Tc_sweep_K >= Tc, continue; end
                P_sat_try = double(py.CoolProp.CoolProp.PropsSI('P','T',Tc_sweep_K,'Q',0,fluid));
                if P_sat_try >= P_threshold
                    T_sat_cond = Tc_sweep_K;  P_sat_cond = P_sat_try;
                    if Tc_sweep_C == T_sweep_C(1), flag_cond='A'; else, flag_cond='B'; end
                    locked = true;  break;
                end
            end
            if ~locked
                Tc_cap_K = T_sweep_C(end) + 273.15;
                if Tc_cap_K > T_min_f && Tc_cap_K < Tc
                    T_sat_cond = Tc_cap_K;
                    P_sat_cond = double(py.CoolProp.CoolProp.PropsSI('P','T',Tc_cap_K,'Q',0,fluid));
                    flag_cond = 'C';
                else
                    error('T_sweep outside range');
                end
            end
        end

        if air_cool_key
            dTc_actual = dTa_locked;
        else
            dTc_actual = (T_sat_cond - 273.15) - dTcond_C - Tc_in_C;
        end
        if dTc_actual < 1
            error('dTc_actual=%.1f°C', dTc_actual);
        end

        %% ---- State 4 ----
        if dTSC_key
            P4 = P_sat_cond*(1 - dp_cond_des);
            T4 = T_sat_cond - dTsc;
            h4 = double(py.CoolProp.CoolProp.PropsSI('H','T',T4,'P',P4,fluid));
            s4 = double(py.CoolProp.CoolProp.PropsSI('S','T',T4,'P',P4,fluid));
            D4 = double(py.CoolProp.CoolProp.PropsSI('D','T',T4,'P',P4,fluid));
        else
            T4 = T_sat_cond;
            P4 = P_sat_cond*(1 - dp_cond_des);
            h4 = double(py.CoolProp.CoolProp.PropsSI('H','T',T4,'Q',0,fluid));
            s4 = double(py.CoolProp.CoolProp.PropsSI('S','T',T4,'Q',0,fluid));
            D4 = double(py.CoolProp.CoolProp.PropsSI('D','T',T4,'Q',0,fluid));
        end
        ex4 = h4 - h0_wf - T0*(s4 - s0_wf);

    catch ME
        fprintf('  SKIP fluid %s: %s\n', fluid_name, ME.message);
        continue;   % 该工质冷凝/死态无法建立 -> 跳过两种配置
    end

    %% =====================================================
    %%  IHE 双配置循环 (-IHE / +IHE)
    %% =====================================================
    for ihe_idx = 1:numel(IHE_options)
        IHE_key = IHE_options(ihe_idx);
        if IHE_key, ihe_lbl = '+IHE'; else, ihe_lbl = '-IHE'; end
        dT_HX = IHE_key * dT_HX_IHE;
        fprintf('  --- %s (%s) ---\n', ihe_lbl, cool_lbl);

        %% ---- P_scan 范围（依赖 IHE，经 dT_HX）----
        T_evap_low = T4 + dT_HX + 10;
        if T_evap_low < Tc - 5
            P_low = double(py.CoolProp.CoolProp.PropsSI('P','T',T_evap_low,'Q',1,fluid));
            P_low = max(P_low, P4*1.1);
        else
            P_low = sup_floor * Pc;
        end
        P_high = Pe_mult_max * Pc;
        if P_high <= P_low
            fprintf('    SKIP: P_scan range invalid\n');
            continue;
        end
        P_scan = linspace(P_low, P_high, n_P);
        N      = numel(P_scan);

        %% =================================================
        %%  brine 温度循环
        %% =================================================
        for t_idx = 1:n_T
          try
            The_in_C = The_in_C_arr(t_idx);
            The_in_K = The_in_C + 273.15;
            T1_sc_K  = The_in_K - dT_hot_end;

            %% 预分配（每个温度重置）
            Wnet_arr    = nan(1,N);
            mode_arr    = zeros(1,N);
            eta_th_arr  = nan(1,N);
            eta_ex_arr  = nan(1,N);
            VFR_arr     = nan(1,N);
            C_spec_arr  = nan(1,N);
            C_total_arr = nan(1,N);
            P1_arr      = nan(1,N);
            P5_arr      = nan(1,N);
            T1_arr      = nan(1,N);
            m_f_arr     = nan(1,N);
            Q_total_arr = nan(1,N);
            Q_in_arr    = nan(1,N);
            Thout_arr   = nan(1,N);
            T5a_arr     = nan(1,N);
            dh_heat_arr = nan(1,N);
            T2_arr    = nan(1,N);
            T5_arr    = nan(1,N);
            Q_IHE_arr = nan(1,N);

            %% 检查并行池（失效则带回退重建）
            ensure_pool(pool_profile, n_workers);

            %% =========================================================
            %%  压力扫描（亚临界 + 超临界）
            %% =========================================================
            parfor a = 1:N
                P_evap = P_scan(a);
                try

                %% =============================================================
                if P_evap < sub_cap * Pc
                %% ★ 亚临界分支
                %% =============================================================
                    Te = double(py.CoolProp.CoolProp.PropsSI('T','P',P_evap,'Q',1,fluid));
                    if ~isfinite(Te) || Te >= Tc - 0.5, continue; end

                    Pe_sat = P_evap;
                    P1     = Pe_sat * (1 - dp_sh);
                    T1     = Te + Tsh_C;
                    if T1 >= Tc - 0.1 || T1 >= The_in_K - dTe_pp_C, continue; end

                    if Tsh_C == 0
                        h1   = double(py.CoolProp.CoolProp.PropsSI('H','T',Te,'Q',1,fluid));
                        s1   = double(py.CoolProp.CoolProp.PropsSI('S','T',Te,'Q',1,fluid));
                        rho1 = double(py.CoolProp.CoolProp.PropsSI('D','T',Te,'Q',1,fluid));
                    else
                        h1   = double(py.CoolProp.CoolProp.PropsSI('H','T',T1,'P',P1,fluid));
                        s1   = double(py.CoolProp.CoolProp.PropsSI('S','T',T1,'P',P1,fluid));
                        rho1 = double(py.CoolProp.CoolProp.PropsSI('D','T',T1,'P',P1,fluid));
                    end
                    if ~isfinite(h1) || ~isfinite(s1), continue; end
                    v1  = 1/rho1;
                    ex1 = h1 - h0_wf - T0*(s1 - s0_wf);

                    if IHE_key
                        P2 = P4 / ((1 - dp_cond_des)*(1 - dp_rec_HS));
                    else
                        P2 = P4 / (1 - dp_cond_des);
                    end
                    h2s  = double(py.CoolProp.CoolProp.PropsSI('H','S',s1,'P',P2,fluid));
                    D2s  = double(py.CoolProp.CoolProp.PropsSI('D','S',s1,'P',P2,fluid));
                    v2s  = 1/D2s;
                    h2   = h1 - eta_t*(h1 - h2s);
                    T2   = double(py.CoolProp.CoolProp.PropsSI('T','H',h2,'P',P2,fluid));
                    s2   = double(py.CoolProp.CoolProp.PropsSI('S','H',h2,'P',P2,fluid));
                    rho2 = double(py.CoolProp.CoolProp.PropsSI('D','H',h2,'P',P2,fluid));
                    v2   = 1/rho2;
                    ex2  = h2 - h0_wf - T0*(s2 - s0_wf);

                    P5a_loc = Pe_sat / ((1 - dp_evap_wf)*(1 - dp_sh));
                    if IHE_key, P5 = P5a_loc + dp_rec_CS; else, P5 = P5a_loc; end

                    h5s = double(py.CoolProp.CoolProp.PropsSI('H','S',s4,'P',P5,fluid));
                    h5  = h4 + (h5s - h4)/eta_p;
                    T5  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5,'P',P5,fluid));
                    s5  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5,'P',P5,fluid));
                    ex5 = h5 - h0_wf - T0*(s5 - s0_wf);

                    if IHE_key
                        T2a = T5 + dT_HX;
                        if T2a >= T2, continue; end
                        P2a  = P2*(1 - dp_rec_HS);
                        h2a  = double(py.CoolProp.CoolProp.PropsSI('H','T',T2a,'P',P2a,fluid));
                        s2a  = double(py.CoolProp.CoolProp.PropsSI('S','T',T2a,'P',P2a,fluid));
                        ex2a = h2a - h0_wf - T0*(s2a - s0_wf);
                        h5a  = h5 + (h2 - h2a);
                        P5a  = P5 - dp_rec_CS;
                        T5a  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5a,'P',P5a,fluid));
                        if T5a >= T2 - dT_HX
                            continue;
                        end
                        s5a  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5a,'P',P5a,fluid));
                        ex5a = h5a - h0_wf - T0*(s5a - s0_wf);
                    else
                        h2a = h2; s2a = s2; T2a = T2; P2a = P2; ex2a = ex2;
                        h5a = h5; s5a = s5; T5a = T5; P5a = P5; ex5a = ex5;
                    end

                    %% 蒸发器夹点（亚临界：含两相区）
                    Th_low = T5a + dTe_pp_C;  Th_high = T1;
                    nhk = 80;  tol_pp = 1e-4;
                    Th_out = 0.5*(Th_low + Th_high);
                    h_sat_liq = double(py.CoolProp.CoolProp.PropsSI('H','P',P5a,'Q',0,fluid));
                    T_sat_liq = double(py.CoolProp.CoolProp.PropsSI('T','P',P5a,'Q',0,fluid));
                    for it = 1:60
                        Th_out = 0.5*(Th_low + Th_high);
                        Thk  = linspace(Th_out, The_in_K, nhk);
                        h_fk = ((Thk - Th_out)./(The_in_K - Th_out))*(h1 - h5a) + h5a;
                        %% 优先向量化反算 Tf_k；失败时逐点 fallback
                        try
                            Tf_k = double(py.CoolProp.CoolProp.PropsSI( ...
                                    'T','H',h_fk,'P',Pe_sat*ones(size(h_fk)),fluid));
                       catch
                            Tf_k = nan(size(h_fk));

                            for kk = 1:numel(h_fk)
                            try
                                Tf_k(kk) = double(py.CoolProp.CoolProp.PropsSI( ...
                                 'T','H',h_fk(kk),'P',Pe_sat,fluid));
                            catch
                                frac  = (h_fk(kk) - h5a)/(h1 - h5a);
                                T_est = T5a + frac*(T1 - T5a);
                                Tf_k(kk) = T_est;
                            end
                         end
                      end
                        dTmin = min(Thk - Tf_k);
                        if abs(dTmin - dTe_pp_C) < tol_pp, break; end
                        if dTmin > dTe_pp_C, Th_high = Th_out; else, Th_low = Th_out; end
                    end
                    Th_out_final = Th_out;
                    if ~isfinite(Th_out_final), continue; end

                    Cp_he   = double(py.CoolProp.CoolProp.PropsSI('C','T',0.5*(The_in_K+Th_out_final),'Q',0,'Water'));
                    Q_total = m_he * Cp_he * (The_in_K - Th_out_final);
                    if ~isfinite(Q_total) || (h1 - h5a) <= 0, continue; end
                    m_f   = Q_total / (h1 - h5a);
                    Q_IHE = m_f * (h2 - h2a);
                    if IHE_key, Q_cnd = m_f*(h2a - h4); else, Q_cnd = m_f*(h2 - h4); end

                    W_t = m_f*(h1 - h2)*eta_m*eta_g;
                    W_p = m_f*(h5 - h4);

                    if air_cool_key
                        A_cnd = Q_cnd / U_cnd;
                        W_parasitic = WS_cnd * 1e3 * A_cnd;
                    else
                        Tc_in_K = Tc_in_C + 273.15;
                        Cp_co = double(py.CoolProp.CoolProp.PropsSI('C','T',Tc_in_K+0.5*dTc_actual,'P',P0,'Water'));
                        m_co  = m_f*(h2a - h4)/(Cp_co*dTc_actual);
                        W_parasitic = m_co*9.81*H_co/eta_p_co;
                    end
                    if simply_parasitic
                        Wnet = 0.9*(W_t - W_p);
                    else
                        Wnet = W_t - W_p - W_parasitic;
                    end
                    if Wnet <= 0, continue; end

                    eta_th = Wnet / (m_f*(h1 - h5a));
                    h_hein = double(py.CoolProp.CoolProp.PropsSI('H','T',The_in_K,'Q',0,'Water'));
                    s_hein = double(py.CoolProp.CoolProp.PropsSI('S','T',The_in_K,'Q',0,'Water'));
                    ex_hein = h_hein - h0_hf - T0*(s_hein - s0_hf);
                    eta_ex  = Wnet / (m_he * ex_hein);
                    VFR = v2s / v1;
                    SP  = sqrt(m_f*v2) / (h1 - h2s)^0.25;
                    mode_flag = 1;

        %% =============================================================
        elseif P_evap > sup_floor * Pc
        %% ★ 超临界分支：固定 P_evap，遍历 T1
        %% =============================================================

            valid_sc = true;

            %% ---- 超临界 T1 扫描范围 ----
            T1_lo = 1.01 * Tc;
            T1_hi = The_in_K - dTe_pp_C - 0.5;

            if T1_hi <= T1_lo
                continue;
            end

            nT1 = 50;
            T1_scan = linspace(T1_lo, T1_hi, nT1);

            Wnet_inner = nan(1,nT1);

            %% ---- 保存每个 T1 的结果 ----
            sc_T1     = nan(1,nT1);
            sc_Wnet   = nan(1,nT1);
            sc_eta_th = nan(1,nT1);
            sc_eta_ex = nan(1,nT1);
            sc_VFR    = nan(1,nT1);
            sc_SP     = nan(1,nT1);
            sc_Thk    = cell(1,nT1);
            sc_Tfk    = cell(1,nT1);

            sc_h1 = nan(1,nT1); sc_s1 = nan(1,nT1); sc_ex1 = nan(1,nT1);
            sc_h2 = nan(1,nT1); sc_s2 = nan(1,nT1); sc_ex2 = nan(1,nT1);
            sc_h2s = nan(1,nT1);

            sc_T2 = nan(1,nT1);  sc_T2a = nan(1,nT1);
            sc_h2a = nan(1,nT1); sc_s2a = nan(1,nT1); sc_ex2a = nan(1,nT1);
            sc_P2a = nan(1,nT1); sc_v2 = nan(1,nT1);

            sc_h5 = nan(1,nT1); sc_s5 = nan(1,nT1); sc_ex5 = nan(1,nT1); sc_T5 = nan(1,nT1);
            sc_h5a = nan(1,nT1); sc_s5a = nan(1,nT1); sc_ex5a = nan(1,nT1);
            sc_T5a = nan(1,nT1); sc_P5a = nan(1,nT1);

            sc_mf = nan(1,nT1);
            sc_Qtotal = nan(1,nT1);
            sc_QIHE = nan(1,nT1);
            sc_Qcnd = nan(1,nT1);

            sc_Wt = nan(1,nT1);
            sc_Wp = nan(1,nT1);

            sc_Thout = nan(1,nT1);
            sc_Cphe = nan(1,nT1);
            sc_Acnd = nan(1,nT1);

            %% ---- 与 T1 无关的压力先算一次 ----
            P1 = P_evap;

            P5a_heater = P1 / ((1 - dp_evap_wf)*(1 - dp_sp));
            if IHE_key
                P5 = P5a_heater + dp_rec_CS;
            else
                P5 = P5a_heater;
            end

            if IHE_key
                P2 = P4 / ((1 - dp_cond_des)*(1 - dp_rec_HS));
            else
                P2 = P4 / (1 - dp_cond_des);
            end

              for aa = 1:nT1
                  T1 = T1_scan(aa);

                try
                    h1   = double(py.CoolProp.CoolProp.PropsSI('H','T',T1,'P',P1,fluid));
                    s1   = double(py.CoolProp.CoolProp.PropsSI('S','T',T1,'P',P1,fluid));
                    rho1 = double(py.CoolProp.CoolProp.PropsSI('D','T',T1,'P',P1,fluid));
                    v1   = 1/rho1;
                    ex1  = h1 - h0_wf - T0*(s1 - s0_wf);

                    h2s  = double(py.CoolProp.CoolProp.PropsSI('H','S',s1,'P',P2,fluid));
                    D2s  = double(py.CoolProp.CoolProp.PropsSI('D','S',s1,'P',P2,fluid));
                    v2s  = 1/D2s;
                    h2   = h1 - eta_t*(h1 - h2s);
                    T2   = double(py.CoolProp.CoolProp.PropsSI('T','H',h2,'P',P2,fluid));
                    s2   = double(py.CoolProp.CoolProp.PropsSI('S','H',h2,'P',P2,fluid));
                    rho2 = double(py.CoolProp.CoolProp.PropsSI('D','H',h2,'P',P2,fluid));
                    v2   = 1/rho2;
                    ex2  = h2 - h0_wf - T0*(s2 - s0_wf);

                    %% guard: 膨胀路径干度检查（entropy-based x_12）
                    x_min_allow = 0.85;
                    n_xchk      = 15;
                    P_xchk      = linspace(P1, P2, n_xchk);
                    wet_flag     = false;
                    for ic = 1:n_xchk
                        Pi_chk = P_xchk(ic);
                        if Pi_chk >= Pc, continue; end
                        try
                            his_chk = double(py.CoolProp.CoolProp.PropsSI('H','S',s1,'P',Pi_chk,fluid));
                            hi_chk  = h1 - eta_t*(h1 - his_chk);
                            si_chk  = double(py.CoolProp.CoolProp.PropsSI('S','H',hi_chk,'P',Pi_chk,fluid));
                            sL_chk  = double(py.CoolProp.CoolProp.PropsSI('S','P',Pi_chk,'Q',0,fluid));
                            sV_chk  = double(py.CoolProp.CoolProp.PropsSI('S','P',Pi_chk,'Q',1,fluid));
                            x_chk   = (si_chk - sL_chk) / (sV_chk - sL_chk);
                            if x_chk < x_min_allow, wet_flag = true; break; end
                        catch
                            continue;
                        end
                    end
                    if wet_flag, continue; end

                    h5s = double(py.CoolProp.CoolProp.PropsSI('H','S',s4,'P',P5,fluid));
                    h5  = h4 + (h5s - h4)/eta_p;
                    T5  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5,'P',P5,fluid));
                    s5  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5,'P',P5,fluid));
                    ex5 = h5 - h0_wf - T0*(s5 - s0_wf);

                    if IHE_key
                        T2a = T5 + dT_HX;
                        if T2a >= T2, continue; end
                        P2a  = P2*(1 - dp_rec_HS);
                        h2a  = double(py.CoolProp.CoolProp.PropsSI('H','T',T2a,'P',P2a,fluid));
                        s2a  = double(py.CoolProp.CoolProp.PropsSI('S','T',T2a,'P',P2a,fluid));
                        ex2a = h2a - h0_wf - T0*(s2a - s0_wf);
                        h5a  = h5 + (h2 - h2a);
                        P5a  = P5 - dp_rec_CS;
                        T5a  = double(py.CoolProp.CoolProp.PropsSI('T','H',h5a,'P',P5a,fluid));
                        if T5a >= T2 - dT_HX
                            continue;
                        end
                        s5a  = double(py.CoolProp.CoolProp.PropsSI('S','H',h5a,'P',P5a,fluid));
                        ex5a = h5a - h0_wf - T0*(s5a - s0_wf);
                    else
                        h2a = h2; s2a = s2; T2a = T2; P2a = P2; ex2a = ex2;
                        h5a = h5; s5a = s5; T5a = T5; P5a = P5; ex5a = ex5;
                    end

                    if T5a >= T1 - dTe_pp_C, continue; end

                    %% 超临界 heater 夹点（全单相）
                    P_flash = P1;
                    Th_low = T5a + dTe_pp_C;  Th_high = T1;
                    nhk = 80;  tol_pp = 1e-4;
                    Th_out = 0.5*(Th_low + Th_high);
                    for it = 1:60
                        Th_out = 0.5*(Th_low + Th_high);
                        Thk  = linspace(Th_out, The_in_K, nhk);
                        h_fk = ((Thk - Th_out)./(The_in_K - Th_out))*(h1 - h5a) + h5a;
                        %% 优先向量化反算 Tf_k；失败或含NaN时逐点 fallback
                    try
                        Tf_k = double(py.CoolProp.CoolProp.PropsSI( ...
                                'T','H',h_fk,'P',P_flash*ones(size(h_fk)),fluid));
                        if any(isnan(Tf_k))
                            error('NaN detected');
                        end
                    catch
                        Tf_k = nan(size(h_fk));
                        for kk = 1:numel(h_fk)
                            try
                                Tf_k(kk) = double(py.CoolProp.CoolProp.PropsSI( ...
                                    'T','H',h_fk(kk),'P',P_flash,fluid));
                            catch
                            end
                            if isnan(Tf_k(kk))
                                frac  = (h_fk(kk) - h5a)/(h1 - h5a);
                                Tf_k(kk) = T5a + frac*(T1 - T5a);
                            end
                        end
                    end
                        dTmin = min(Thk - Tf_k);
                        if abs(dTmin - dTe_pp_C) < tol_pp, break; end
                        if dTmin > dTe_pp_C, Th_high = Th_out; else, Th_low = Th_out; end
                    end
                    Th_out_final = Th_out;
                    if ~isfinite(Th_out_final), continue; end

                    Cp_he   = double(py.CoolProp.CoolProp.PropsSI('C','T',0.5*(The_in_K+Th_out_final),'Q',0,'Water'));
                    Q_total = m_he * Cp_he * (The_in_K - Th_out_final);
                    if ~isfinite(Q_total) || (h1 - h5a) <= 0, continue; end
                    m_f   = Q_total / (h1 - h5a);
                    Q_IHE = m_f * (h2 - h2a);
                    if IHE_key, Q_cnd = m_f*(h2a - h4); else, Q_cnd = m_f*(h2 - h4); end

                    W_t = m_f*(h1 - h2)*eta_m*eta_g;
                    W_p = m_f*(h5 - h4);

                    if air_cool_key
                        A_cnd = Q_cnd / U_cnd;
                        W_parasitic = WS_cnd * 1e3 * A_cnd;
                    else
                        Tc_in_K = Tc_in_C + 273.15;
                        Cp_co = double(py.CoolProp.CoolProp.PropsSI('C','T',Tc_in_K+0.5*dTc_actual,'P',P0,'Water'));
                        m_co  = m_f*(h2a - h4)/(Cp_co*dTc_actual);
                        W_parasitic = m_co*9.81*H_co/eta_p_co;
                    end
                    if simply_parasitic
                        Wnet = 0.9*(W_t - W_p);
                    else
                        Wnet = W_t - W_p - W_parasitic;
                    end
                    if Wnet <= 0, continue; end

                    eta_th = Wnet / (m_f*(h1 - h5a));
                    h_hein = double(py.CoolProp.CoolProp.PropsSI('H','T',The_in_K,'Q',0,'Water'));
                    s_hein = double(py.CoolProp.CoolProp.PropsSI('S','T',The_in_K,'Q',0,'Water'));
                    ex_hein = h_hein - h0_hf - T0*(s_hein - s0_hf);
                    eta_ex  = Wnet / (m_he * ex_hein);
                    VFR = v2s / v1;
                    SP  = sqrt(m_f*v2) / (h1 - h2s)^0.25;
                    mode_flag = 2;

                    Wnet_inner(aa) = Wnet;

                    sc_T1(aa)     = T1;
                    sc_Wnet(aa)   = Wnet;
                    sc_eta_th(aa) = eta_th;
                    sc_eta_ex(aa) = eta_ex;
                    sc_VFR(aa)    = VFR;
                    sc_SP(aa)     = SP;

                    sc_h1(aa) = h1; sc_s1(aa) = s1; sc_ex1(aa) = ex1;
                    sc_h2(aa) = h2; sc_s2(aa) = s2; sc_ex2(aa) = ex2;
                    sc_h2s(aa) = h2s;

                    sc_T2(aa) = T2;   sc_T2a(aa) = T2a;
                    sc_h2a(aa) = h2a; sc_s2a(aa) = s2a; sc_ex2a(aa) = ex2a;
                    sc_P2a(aa) = P2a; sc_v2(aa) = v2;

                    sc_h5(aa) = h5; sc_s5(aa) = s5; sc_ex5(aa) = ex5; sc_T5(aa) = T5;
                    sc_h5a(aa) = h5a; sc_s5a(aa) = s5a; sc_ex5a(aa) = ex5a;
                    sc_T5a(aa) = T5a; sc_P5a(aa) = P5a;

                    sc_mf(aa) = m_f;
                    sc_Qtotal(aa) = Q_total;
                    sc_QIHE(aa) = Q_IHE;
                    sc_Qcnd(aa) = Q_cnd;

                    sc_Wt(aa) = W_t;
                    sc_Wp(aa) = W_p;

                    sc_Thout(aa)  = Th_out_final;
                    sc_Cphe(aa)   = Cp_he;
                    sc_Thk{aa}    = Thk;
                    sc_Tfk{aa}    = Tf_k;

                    if exist('A_cnd','var')
                        sc_Acnd(aa) = A_cnd;
                    end

                catch
                    continue;
                end

            end  % T1 scan

                 %% ---- 选择该 P_evap 下的最优 T1 ----
                 valid_T1_idx = find(isfinite(Wnet_inner));

                  if isempty(valid_T1_idx)
                      continue;
                  end

                  [Wnet_best_sc, rel_idx] = max(Wnet_inner(valid_T1_idx));
                  idx_best = valid_T1_idx(rel_idx);

                %% ---- 将最优 T1 对应的结果写回主变量，供后续成本计算使用 ----
                   T1 = sc_T1(idx_best);

                   Wnet   = sc_Wnet(idx_best);
                   eta_th = sc_eta_th(idx_best);
                   eta_ex = sc_eta_ex(idx_best);
                   VFR    = sc_VFR(idx_best);
                   SP     = sc_SP(idx_best);
                   v2     = sc_v2(idx_best);

                   h1  = sc_h1(idx_best);
                   s1  = sc_s1(idx_best);
                   ex1 = sc_ex1(idx_best);

                   h2  = sc_h2(idx_best);
                   s2  = sc_s2(idx_best);
                   ex2 = sc_ex2(idx_best);
                   h2s = sc_h2s(idx_best);

                   T2  = sc_T2(idx_best);
                   T2a = sc_T2a(idx_best);

                   h2a  = sc_h2a(idx_best);
                   s2a  = sc_s2a(idx_best);
                   ex2a = sc_ex2a(idx_best);
                   P2a  = sc_P2a(idx_best);

                   h5  = sc_h5(idx_best);
                   s5  = sc_s5(idx_best);
                   ex5 = sc_ex5(idx_best);
                   T5  = sc_T5(idx_best);

                   h5a  = sc_h5a(idx_best);
                   s5a  = sc_s5a(idx_best);
                   ex5a = sc_ex5a(idx_best);
                   T5a  = sc_T5a(idx_best);
                   P5a  = sc_P5a(idx_best);

                  m_f     = sc_mf(idx_best);
                  Q_total = sc_Qtotal(idx_best);
                  Q_IHE   = sc_QIHE(idx_best);
                  Q_cnd   = sc_Qcnd(idx_best);

                  W_t = sc_Wt(idx_best);
                  W_p = sc_Wp(idx_best);

                  Th_out_final = sc_Thout(idx_best);
                  Cp_he        = sc_Cphe(idx_best);

                  Thk  = sc_Thk{idx_best};
                  Tf_k = sc_Tfk{idx_best};

                  if air_cool_key
                       A_cnd = sc_Acnd(idx_best);
                  end

                  mode_flag = 2;
                else
                    continue;   % 死区
                end  % sub/sup/dead

                %% =============================================================
                %%  ★ 成本计算（两分支共用）
                %% =============================================================
                C0_PHE = 1746e3;  UA0_PHE = 4000e3;
                a1_PHE = 0.03881; a2_PHE = -0.11272; a3_PHE = 0.08183;
                p_alpha_PHE_bar = max([P1, P5a]) / 1e5;
                alpha_PHE = 10^(a1_PHE + a2_PHE*log10(p_alpha_PHE_bar) + ...
                        a3_PHE*(log10(p_alpha_PHE_bar))^2);

                UA_PHE = 0;
                for j = 1:numel(Thk)-1
                    dQ_j  = m_he*Cp_he*(Thk(j+1)-Thk(j));
                    dT_lo = max(Thk(j)-Tf_k(j), 0.05);
                    dT_hi = max(Thk(j+1)-Tf_k(j+1), 0.05);
                    if abs(dT_hi-dT_lo) < 0.01
                        dTlm_j = 0.5*(dT_lo+dT_hi);
                    else
                        dTlm_j = (dT_hi-dT_lo)/log(dT_hi/dT_lo);
                    end
                    UA_PHE = UA_PHE + abs(dQ_j)/dTlm_j;
                end
                C_PHE = alpha_PHE * C0_PHE * (UA_PHE/UA0_PHE)^0.9;

                if IHE_key
                   C0_REC = 303e3; UA0_REC = 650e3;
                   a1_REC = -0.00164; a2_REC = -0.00627; a3_REC = 0.0123;
                   p_alpha_REC_bar = max([P2, P2a, P5, P5a]) / 1e5;
                   alpha_REC = 10^(a1_REC + a2_REC*log10(p_alpha_REC_bar) + ...
                            a3_REC*(log10(p_alpha_REC_bar))^2);

                   dT1_rec = T2 - T5a;
                   dT2_rec = T2a - T5;
                   if dT1_rec < 0.1 || dT2_rec < 0.1
                      continue;   % 温度交叉，跳过
                   end
                   if abs(dT1_rec - dT2_rec) < 0.01
                       dTlm_REC = 0.5*(dT1_rec + dT2_rec);   % 退化为算术平均
                   else
                       dTlm_REC = (dT1_rec - dT2_rec) / log(dT1_rec / dT2_rec);
                   end

                   UA_REC = Q_IHE / dTlm_REC;
                   C_REC  = alpha_REC * C0_REC * (UA_REC / UA0_REC)^0.9;
                 else
                   C_REC = 0;
                 end

                if air_cool_key
                    C_cond_USD = C0_cnd_air*(A_cnd/A0_cnd_air)^0.9;
                else
                    Q_cond_kW = Q_cnd/1e3;
                    Q_unit_max_list = [180,200,200,450,550];
                    C_unit_list     = [2589.46,2826.92,2966.92,3899.23,5209.23];
                    n_option = numel(Q_unit_max_list);
                    N_unit_list = nan(1,n_option); C_total_list = nan(1,n_option);
                    for i = 1:n_option
                        N_unit_list(i)  = ceil(Q_cond_kW/Q_unit_max_list(i));
                        C_total_list(i) = N_unit_list(i)*C_unit_list(i);
                    end
                    [C_cond_USD,~] = min(C_total_list);
                end

                C0_gen = 233e3; Wel_0_gen = 5000e3;
                C_gen  = C0_gen*(Wnet/Wel_0_gen)^0.67;
                C0_pmp = 17e3;  Wel_0_p = 200e3;
                C_pmp  = C0_pmp*(W_p/Wel_0_p)^0.67;

                C0_turb = 1435e3; n0_turb = 2; SP0_turb = 0.18;
                dh_max_stage = 65e3;
                if VFR > 4, n_vfr = ceil(log(VFR)/log(4)); else, n_vfr = 1; end
                dh_is_total = h1 - h2s;
                n_dh   = ceil(dh_is_total/dh_max_stage);
                n_turb = max(n_vfr, n_dh);
                SP_stage = sqrt(m_f*v2)/((dh_is_total/n_turb)^0.25);
                C_turb   = C0_turb*(n_turb/n0_turb)^0.5*(SP_stage/SP0_turb)^1.1;

                C_total = C_PHE + C_REC + C_cond_USD + C_gen + C_pmp + C_turb;
                C_spec  = C_total / (Wnet/1e3);

                %% ======== 存储本扫描点 ========
                Wnet_arr(a)    = Wnet;
                mode_arr(a)    = mode_flag;
                eta_th_arr(a)  = eta_th;
                eta_ex_arr(a)  = eta_ex;
                VFR_arr(a)     = VFR;
                C_spec_arr(a)  = C_spec;
                C_total_arr(a) = C_total;
                P1_arr(a)      = P1;
                P5_arr(a)      = P5;
                T1_arr(a)      = T1 - 273.15;
                m_f_arr(a)     = m_f;
                Q_total_arr(a) = Q_total;
                Q_in_arr(a)    = m_f*(h1 - h5a);
                Thout_arr(a)   = Th_out_final - 273.15;
                T5a_arr(a)     = T5a - 273.15;
                dh_heat_arr(a) = h1 - h5a;
                T2_arr(a)    = T2 - 273.15;
                T5_arr(a)    = T5 - 273.15;
                Q_IHE_arr(a) = Q_IHE;

                catch ME
                    fprintf('Skip: Tbrine=%g C, P=%.3f MPa, error: %s\n', ...
                The_in_C, P_evap/1e6, ME.message);
                    continue;
                end
            end  % pressure sweep (parfor)

            %% =========================================================
            %%  全局最优点：亚临界 + 超临界合并，取 Wnet 最大
            %%  -> 每个 brine 温度只保留一个点
            %% =========================================================
            val_i = find(mode_arr > 0 & isfinite(Wnet_arr));
            if ~isempty(val_i)
                [~,k] = max(Wnet_arr(val_i));
                j = val_i(k);                       % 全局最优扫描点
                if mode_arr(j) == 1, md = "Subcritical"; else, md = "Supercritical"; end
                row = row + 1;
                R_Fluid(row)=fluid_name; R_Config(row)=ihe_lbl; R_Mode(row)=md;
                R_Tbrine(row)=The_in_C;  R_P(row)=P_scan(j)/1e6; R_T1(row)=T1_arr(j);
                R_Wnet(row)=Wnet_arr(j)/1e3; R_etath(row)=eta_th_arr(j)*100;
                R_etaex(row)=eta_ex_arr(j)*100; R_Cspec(row)=C_spec_arr(j);
                fprintf('    T=%3d  %-13s P=%5.2f MPa  T1=%5.1fC  Wnet=%8.1f kW  th=%5.2f%%  ex=%5.2f%%  C=%7.0f $/kW\n', ...
                    The_in_C, md, R_P(row), R_T1(row), R_Wnet(row), ...
                    R_etath(row), R_etaex(row), R_Cspec(row));
            else
                fprintf('    T=%3d  no valid point\n', The_in_C);
            end

          catch ME
            % 软性 parfor 错误(如 worker 退出)在此被接住，跳过该 brine 点；
            % 下一 t_idx 的 ensure_pool 会重建失效的池。真段错误无法在此捕获。
            fprintf('    SKIP %s T=%3d: %s\n', ihe_lbl, The_in_C_arr(t_idx), ME.message);
            continue;
          end
        end  % t_idx (brine loop)
    end  % ihe_idx

    %% ---------- 每工质结束：增量保存,防止中途崩溃丢失已完成结果 ----------
    if row > 0
        ix = 1:row;
        try
            checkpoint = table(R_Fluid(ix), R_Tbrine(ix), R_Config(ix), R_Mode(ix), ...
                R_P(ix), R_T1(ix), R_Wnet(ix), R_etath(ix), R_etaex(ix), R_Cspec(ix), ...
                'VariableNames', {'Fluid','Tbrine_C','Config','Mode','P_MPa','T1_C', ...
                'Wnet_kW','eta_th_pct','eta_ex_pct','Cspec_USD_per_kW'});
            write_scan_csv(checkpoint, partial_csv);
        catch ME
            warning('AppendixC:CheckpointWriteFailed', ...
                '检查点保存失败，继续扫描。文件 %s\n底层错误 %s', partial_csv, ME.message);
        end
    end
end  % f_idx

%% =========================================================
%%  汇总结果表
%% =========================================================
if row == 0
    error('AppendixC:NoValidPoints', '扫描未得到有效最优点。请查看各工况的 MATLAB 输出。');
else
    idx = 1:row;
    ResultsTable = table( ...
        R_Fluid(idx), R_Tbrine(idx), R_Config(idx), R_Mode(idx), ...
        R_P(idx), R_T1(idx), R_Wnet(idx), R_etath(idx), R_etaex(idx), R_Cspec(idx), ...
        'VariableNames', {'Fluid','Tbrine_C','Config','Mode', ...
        'P_MPa','T1_C','Wnet_kW','eta_th_pct','eta_ex_pct','Cspec_USD_per_kW'});

    ResultsTable = sortrows(ResultsTable, {'Fluid','Config','Tbrine_C'});
    write_scan_csv(ResultsTable, final_csv);
    fprintf('\n已保存 %d 条有效最优点至 %s\n', height(ResultsTable), final_csv);
    disp(ResultsTable);

    %% =========================================================
    %%  可选：透视为 工质×brine 矩阵（指定 Config，单一指标）
    %%  改 cfg 取 '+IHE'；改 metric 取 'eta_th_pct' / 'eta_ex_pct' / 'Cspec_USD_per_kW'
    %% =========================================================
    cfg    = "-IHE";
    metric = 'Wnet_kW';
    sel    = ResultsTable(ResultsTable.Config==cfg, :);
    if ~isempty(sel)
        PivotTable = unstack(sel(:,{'Fluid','Tbrine_C',metric}), metric, 'Tbrine_C');
        fprintf('\n--- Pivot: %s | %s (rows=fluid, cols=Tbrine) ---\n', metric, cfg);
        disp(PivotTable);
    end
end

%% =========================================================
%%  本地函数（脚本末尾）
%% =========================================================
function p = ensure_pool(profile, nw)
%  创建或复用并行池；指定 profile 不可用时自动回退到默认本地 profile。
    p = gcp('nocreate');
    if ~isempty(p) && isvalid(p)
        return;
    end
    try
        p = parpool(profile, nw);
    catch
        try
            p = parpool('Processes', nw);   % R2020a+ 默认本地 profile
        catch
            p = parpool(nw);                % 最终回退：默认配置
        end
    end
end
function run_dir = create_run_output_dir(output_root)
% 优先写入脚本旁的目录。若该位置不可写，使用系统临时目录。
    roots = {output_root, fullfile(tempdir, 'Appendix_C_results')};
    for k = 1:numel(roots)
        root_dir = roots{k};
        [created, message] = mkdir(root_dir);
        if created
            candidate = tempname(root_dir);
            [created, message] = mkdir(candidate);
            if created
                run_dir = candidate;
                return;
            end
        end
        fprintf(2, '无法在 %s 创建结果目录。%s\n', root_dir, message);
    end

    error('AppendixC:OutputDirectoryUnavailable', ...
        '无法创建结果目录。请将 output_root 设为有写入权限的位置。');
end

function write_scan_csv(results, csv_path)
% 将虚部为零的成本列写成普通实数，便于直接读取 CSV。
    if all(imag(results.Cspec_USD_per_kW) == 0)
        results.Cspec_USD_per_kW = real(results.Cspec_USD_per_kW);
    end

    temporary_csv = [tempname(fileparts(csv_path)), '.csv'];
    try
        writetable(results, temporary_csv);
        [moved, message] = movefile(temporary_csv, csv_path, 'f');
        if ~moved
            error('AppendixC:CSVMoveFailed', '%s', message);
        end
    catch ME
        if isfile(temporary_csv)
            delete(temporary_csv);
        end
        error('AppendixC:CSVWriteFailed', ...
            '无法保存 CSV 文件 %s\n底层错误 %s', csv_path, ME.message);
    end
end
